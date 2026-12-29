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

/* ---------- OS Cryptographic PRNG (`crypto.random_bytes`) ---------- */

#if defined(__linux__)
#include <sys/syscall.h>
#endif

static void grace_csprng_fill(uint8_t *buf, size_t len) {
    if (!buf || len == 0) return;
#if defined(_WIN32)
    typedef unsigned char (WINAPI *RtlGenRandomFn)(void *, unsigned long);
    static RtlGenRandomFn fn_rtl = NULL;
    static _Atomic int inited = 0;
    if (atomic_load_explicit(&inited, memory_order_acquire) == 0) {
        HMODULE adv = LoadLibraryA("advapi32.dll");
        if (adv) fn_rtl = (RtlGenRandomFn)(void *)GetProcAddress(adv, "SystemFunction036");
        atomic_store_explicit(&inited, 1, memory_order_release);
    }
    if (fn_rtl && fn_rtl(buf, (unsigned long)len)) return;
    grace_trap("csprng_failed", "Windows CSPRNG failed");
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
    arc4random_buf(buf, len);
#else
    size_t got = 0;
#if defined(__linux__) && defined(SYS_getrandom)
    while (got < len) {
        long r = syscall(SYS_getrandom, buf + got, len - got, 0);
        if (r > 0) { got += (size_t)r; continue; }
        if (r < 0 && errno == EINTR) continue;
        break;
    }
    if (got == len) return;
#endif
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd < 0) grace_trap("csprng_failed", "failed to open /dev/urandom");
    while (got < len) {
        ssize_t r = read(fd, buf + got, len - got);
        if (r > 0) { got += (size_t)r; continue; }
        if (r < 0 && errno == EINTR) continue;
        close(fd);
        grace_trap("csprng_failed", "short read from /dev/urandom");
    }
    close(fd);
#endif
}

GraceBytes *grace_crypto_random_bytes(int64_t n) {
    if (n <= 0) return grace_bytes_new();
    GraceBytes *b = grace_bytes_zeroed(n);
    grace_csprng_fill(b->data, (size_t)n);
    return b;
}

void grace_crypto_fill_random(GraceBytes *b) {
    if (!b || b->len <= 0) return;
    grace_csprng_fill(b->data, (size_t)b->len);
}

/* ---------- SHA-384 & SHA-512 (FIPS 180-4) ---------- */

static const uint64_t SHA512_K[80] = {
    0x428a2f98d728ae22ULL,0x7137449123ef65cdULL,0xb5c0fbcfec4d3b2fULL,0xe9b5dba58189dbbcULL,
    0x3956c25bf348b538ULL,0x59f111f1b605d019ULL,0x923f82a4af194f9bULL,0xab1c5ed5da6d8118ULL,
    0xd807aa98a3030242ULL,0x12835b0145706fbeULL,0x243185be4ee4b28cULL,0x550c7dc3d5ffb4e2ULL,
    0x72be5d74f27b896fULL,0x80deb1fe3b1696b1ULL,0x9bdc06a725c71235ULL,0xc19bf174cf692694ULL,
    0xe49b69c19ef14ad2ULL,0xefbe4786384f25e3ULL,0x0fc19dc68b8cd5b5ULL,0x240ca1cc77ac9c65ULL,
    0x2de92c6f592b0275ULL,0x4a7484aa6ea6e483ULL,0x5cb0a9dcbd41fbd4ULL,0x76f988da831153b5ULL,
    0x983e5152ee66dfabULL,0xa831c66d2db43210ULL,0xb00327c898fb213fULL,0xbf597fc7beef0ee4ULL,
    0xc6e00bf33da88fc2ULL,0xd5a79147930aa725ULL,0x06ca6351e003826fULL,0x142929670a0e6e70ULL,
    0x27b70a8546d22ffcULL,0x2e1b21385c26c926ULL,0x4d2c6dfc5ac42aedULL,0x53380d139d95b3dfULL,
    0x650a73548baf63deULL,0x766a0abb3c77b2a8ULL,0x81c2c92e47edaee6ULL,0x92722c851482353bULL,
    0xa2bfe8a14cf10364ULL,0xa81a664bbc423001ULL,0xc24b8b70d0f89791ULL,0xc76c51a30654be30ULL,
    0xd192e819d6ef5218ULL,0xd69906245565a910ULL,0xf40e35855771202aULL,0x106aa07032bbd1b8ULL,
    0x19a4c116b8d2d0c8ULL,0x1e376c085141ab53ULL,0x2748774cdf8eeb99ULL,0x34b0bcb5e19b48a8ULL,
    0x391c0cb3c5c95a63ULL,0x4ed8aa4ae3418acbULL,0x5b9cca4f7763e373ULL,0x682e6ff3d6b2b8a3ULL,
    0x748f82ee5defb2fcULL,0x78a5636f43172f60ULL,0x84c87814a1f0ab72ULL,0x8cc702081a6439ecULL,
    0x90befffa23631e28ULL,0xa4506cebde82bde9ULL,0xbef9a3f7b2c67915ULL,0xc67178f2e372532bULL,
    0xca273eceea26619cULL,0xd186b8c721c0c207ULL,0xeada7dd6cde0eb1eULL,0xf57d4f7fee6ed178ULL,
    0x06f067aa72176fbaULL,0x0a637dc5a2c898a6ULL,0x113f9804bef90daeULL,0x1b710b35131c471bULL,
    0x28db77f523047d84ULL,0x32caab7b40c72493ULL,0x3c9ebe0a15c9bebcULL,0x431d67c49c100d4cULL,
    0x4cc5d4becb3e42b6ULL,0x597f299cfc657e2aULL,0x5fcb6fab3ad6faecULL,0x6c44198c4a475817ULL
};

static inline uint64_t sha512_rotr(uint64_t x, unsigned n) { return (x >> n) | (x << (64u - n)); }

static void sha512_compress(uint64_t st[8], const uint8_t *blk, size_t nblocks) {
    for (size_t nb = 0; nb < nblocks; nb++, blk += 128) {
        uint64_t w[80];
        for (int i = 0; i < 16; i++) {
            uint64_t v; memcpy(&v, blk + i * 8, 8);
            w[i] = __builtin_bswap64(v);
        }
        for (int i = 16; i < 80; i++) {
            uint64_t s0 = sha512_rotr(w[i-15], 1) ^ sha512_rotr(w[i-15], 8) ^ (w[i-15] >> 7);
            uint64_t s1 = sha512_rotr(w[i-2], 19) ^ sha512_rotr(w[i-2], 61) ^ (w[i-2] >> 6);
            w[i] = w[i-16] + s0 + w[i-7] + s1;
        }
        uint64_t a=st[0], b=st[1], c=st[2], d=st[3], e=st[4], f=st[5], g=st[6], h=st[7];
        for (int i = 0; i < 80; i++) {
            uint64_t S1 = sha512_rotr(e, 14) ^ sha512_rotr(e, 18) ^ sha512_rotr(e, 41);
            uint64_t ch = (e & f) ^ ((~e) & g);
            uint64_t t1 = h + S1 + ch + SHA512_K[i] + w[i];
            uint64_t S0 = sha512_rotr(a, 28) ^ sha512_rotr(a, 34) ^ sha512_rotr(a, 39);
            uint64_t maj = (a & b) ^ (a & c) ^ (b & c);
            uint64_t t2 = S0 + maj;
            h = g; g = f; f = e; e = d + t1;
            d = c; c = b; b = a; a = t1 + t2;
        }
        st[0]+=a; st[1]+=b; st[2]+=c; st[3]+=d;
        st[4]+=e; st[5]+=f; st[6]+=g; st[7]+=h;
    }
}

static void grace_sha512_core(const uint8_t *data, size_t len, uint8_t *out, int is_384) {
    uint64_t st[8];
    if (is_384) {
        st[0]=0xcbbb9d5dc1059ed8ULL; st[1]=0x629a292a367cd507ULL;
        st[2]=0x9159015a3070dd17ULL; st[3]=0x152fecd8f70e5939ULL;
        st[4]=0x67332667ffc00b31ULL; st[5]=0x8eb44a8768581511ULL;
        st[6]=0xdb0c2e0d64f98fa7ULL; st[7]=0x47b5481dbefa4fa4ULL;
    } else {
        st[0]=0x6a09e667f3bcc908ULL; st[1]=0xbb67ae8584caa73bULL;
        st[2]=0x3c6ef372fe94f82bULL; st[3]=0xa54ff53a5f1d36f1ULL;
        st[4]=0x510e527fade682d1ULL; st[5]=0x9b05688c2b3e6c1fULL;
        st[6]=0x1f83d9abfb41bd6bULL; st[7]=0x5be0cd19137e2179ULL;
    }
    size_t full = len >> 7;
    if (full > 0) sha512_compress(st, data, full);
    uint8_t tail[256];
    memset(tail, 0, sizeof(tail));
    size_t rem = len & 127u;
    if (rem > 0) memcpy(tail, data + (full << 7), rem);
    tail[rem] = 0x80u;
    size_t tblocks = (rem >= 112) ? 2 : 1;
    uint64_t hi = __builtin_bswap64((uint64_t)(len >> 61));
    uint64_t lo = __builtin_bswap64((uint64_t)len << 3);
    memcpy(tail + tblocks * 128 - 16, &hi, 8);
    memcpy(tail + tblocks * 128 - 8, &lo, 8);
    sha512_compress(st, tail, tblocks);
    int words = is_384 ? 6 : 8;
    for (int i = 0; i < words; i++) {
        uint64_t be = __builtin_bswap64(st[i]);
        memcpy(out + i * 8, &be, 8);
    }
}

GraceBytes *grace_crypto_sha384_raw(GraceBytes *b) {
    GraceBytes *out = grace_bytes_zeroed(48);
    grace_sha512_core(b && b->data ? b->data : (const uint8_t *)"", b ? (size_t)b->len : 0, out->data, 1);
    return out;
}

char *grace_crypto_sha384_bytes(GraceBytes *b) {
    uint8_t d[48];
    grace_sha512_core(b && b->data ? b->data : (const uint8_t *)"", b ? (size_t)b->len : 0, d, 1);
    return grace_hex_encode_raw(d, 48);
}

GraceBytes *grace_crypto_sha512_raw(GraceBytes *b) {
    GraceBytes *out = grace_bytes_zeroed(64);
    grace_sha512_core(b && b->data ? b->data : (const uint8_t *)"", b ? (size_t)b->len : 0, out->data, 0);
    return out;
}

char *grace_crypto_sha512_bytes(GraceBytes *b) {
    uint8_t d[64];
    grace_sha512_core(b && b->data ? b->data : (const uint8_t *)"", b ? (size_t)b->len : 0, d, 0);
    return grace_hex_encode_raw(d, 64);
}

/* ---------- SHA-1 (RFC 3174 — strictly for RFC 6455 WebSocket handshake) ---------- */

static void grace_sha1_digest(const uint8_t *data, size_t len, uint8_t out[20]) {
    uint32_t h0=0x67452301u, h1=0xefcdab89u, h2=0x98badcfeu, h3=0x10325476u, h4=0xc3d2e1f0u;
    size_t total_blocks = ((len + 9 + 63) >> 6);
    uint8_t tail[128];
    size_t full = len >> 6;
    for (size_t bi = 0; bi < total_blocks; bi++) {
        const uint8_t *blk;
        if (bi < full) {
            blk = data + (bi << 6);
        } else {
            if (bi == full) {
                memset(tail, 0, sizeof(tail));
                size_t rem = len & 63u;
                if (rem > 0) memcpy(tail, data + (full << 6), rem);
                tail[rem] = 0x80u;
                size_t tblocks = (rem >= 56) ? 2 : 1;
                uint64_t bitlen = __builtin_bswap64((uint64_t)len * 8ULL);
                memcpy(tail + tblocks * 64 - 8, &bitlen, 8);
            }
            blk = tail + ((bi - full) << 6);
        }
        uint32_t w[80];
        for (int i = 0; i < 16; i++) {
            uint32_t v; memcpy(&v, blk + i * 4, 4);
            w[i] = __builtin_bswap32(v);
        }
        for (int i = 16; i < 80; i++) {
            uint32_t t = w[i-3] ^ w[i-8] ^ w[i-14] ^ w[i-16];
            w[i] = (t << 1) | (t >> 31);
        }
        uint32_t a=h0, b=h1, c=h2, d=h3, e=h4;
        for (int i = 0; i < 80; i++) {
            uint32_t f, k;
            if (i < 20)      { f = (b & c) | ((~b) & d); k = 0x5a827999u; }
            else if (i < 40) { f = b ^ c ^ d;            k = 0x6ed9eba1u; }
            else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8f1bbcdcu; }
            else             { f = b ^ c ^ d;            k = 0xca62c1d6u; }
            uint32_t tmp = ((a << 5) | (a >> 27)) + f + e + k + w[i];
            e = d; d = c; c = (b << 30) | (b >> 2); b = a; a = tmp;
        }
        h0+=a; h1+=b; h2+=c; h3+=d; h4+=e;
    }
    uint32_t st[5] = { h0, h1, h2, h3, h4 };
    for (int i = 0; i < 5; i++) {
        uint32_t be = __builtin_bswap32(st[i]);
        memcpy(out + i * 4, &be, 4);
    }
}

GraceBytes *grace_crypto_sha1_raw(GraceBytes *b) {
    GraceBytes *out = grace_bytes_zeroed(20);
    grace_sha1_digest(b && b->data ? b->data : (const uint8_t *)"", b ? (size_t)b->len : 0, out->data);
    return out;
}

/* ---------- Raw Bytes HMAC-SHA256 / HMAC-SHA384 / HMAC-SHA512 ---------- */

GraceBytes *grace_crypto_hmac_sha256_raw(GraceBytes *key, GraceBytes *msg) {
    const uint8_t *kp = (key && key->data) ? key->data : (const uint8_t *)"";
    size_t klen = key ? (size_t)key->len : 0;
    const uint8_t *mp = (msg && msg->data) ? msg->data : (const uint8_t *)"";
    size_t mlen = msg ? (size_t)msg->len : 0;
    uint8_t kblk[64];
    memset(kblk, 0, 64);
    if (klen > 64) grace_sha256_digest(kp, klen, kblk);
    else if (klen > 0) memcpy(kblk, kp, klen);
    uint8_t stack_ibuf[512];
    uint8_t *ibuf = (64 + mlen <= sizeof(stack_ibuf)) ? stack_ibuf : (uint8_t *)malloc(64 + mlen);
    for (int i = 0; i < 64; i++) ibuf[i] = kblk[i] ^ 0x36u;
    if (mlen > 0) memcpy(ibuf + 64, mp, mlen);
    uint8_t inner[32];
    grace_sha256_digest(ibuf, 64 + mlen, inner);
    if (ibuf != stack_ibuf) free(ibuf);
    uint8_t obuf[96];
    for (int i = 0; i < 64; i++) obuf[i] = kblk[i] ^ 0x5cu;
    memcpy(obuf + 64, inner, 32);
    GraceBytes *out = grace_bytes_zeroed(32);
    grace_sha256_digest(obuf, 96, out->data);
    return out;
}

static GraceBytes *grace_crypto_hmac_sha512_family(GraceBytes *key, GraceBytes *msg, int is_384) {
    const uint8_t *kp = (key && key->data) ? key->data : (const uint8_t *)"";
    size_t klen = key ? (size_t)key->len : 0;
    const uint8_t *mp = (msg && msg->data) ? msg->data : (const uint8_t *)"";
    size_t mlen = msg ? (size_t)msg->len : 0;
    size_t dlen = is_384 ? 48 : 64;
    uint8_t kblk[128];
    memset(kblk, 0, 128);
    if (klen > 128) grace_sha512_core(kp, klen, kblk, is_384);
    else if (klen > 0) memcpy(kblk, kp, klen);
    uint8_t stack_ibuf[512];
    uint8_t *ibuf = (128 + mlen <= sizeof(stack_ibuf)) ? stack_ibuf : (uint8_t *)malloc(128 + mlen);
    for (int i = 0; i < 128; i++) ibuf[i] = kblk[i] ^ 0x36u;
    if (mlen > 0) memcpy(ibuf + 128, mp, mlen);
    uint8_t inner[64];
    grace_sha512_core(ibuf, 128 + mlen, inner, is_384);
    if (ibuf != stack_ibuf) free(ibuf);
    uint8_t obuf[192];
    for (int i = 0; i < 128; i++) obuf[i] = kblk[i] ^ 0x5cu;
    memcpy(obuf + 128, inner, dlen);
    GraceBytes *out = grace_bytes_zeroed((int64_t)dlen);
    grace_sha512_core(obuf, 128 + dlen, out->data, is_384);
    return out;
}

GraceBytes *grace_crypto_hmac_sha384_raw(GraceBytes *key, GraceBytes *msg) {
    return grace_crypto_hmac_sha512_family(key, msg, 1);
}

GraceBytes *grace_crypto_hmac_sha512_raw(GraceBytes *key, GraceBytes *msg) {
    return grace_crypto_hmac_sha512_family(key, msg, 0);
}

/* ---------- Hardware-Accelerated AES-128-GCM & AES-256-GCM (NIST SP 800-38D) ---------- */

static const uint8_t AES_SBOX[256] = {
    0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
    0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
    0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
    0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
    0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
    0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
    0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
    0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
    0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
    0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
    0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
    0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
    0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
    0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
    0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
    0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16
};

static inline uint8_t aes_xtime(uint8_t x) { return (uint8_t)((x << 1) ^ ((x & 0x80u) ? 0x1bu : 0u)); }

static void aes_key_expand_sw(const uint8_t *key, int key_len, uint8_t rk[240], int *nr_out) {
    static const uint8_t RCON[10] = { 0x01,0x02,0x04,0x08,0x10,0x20,0x40,0x80,0x1b,0x36 };
    int nk = key_len / 4;
    int nr = nk + 6;
    *nr_out = nr;
    memcpy(rk, key, (size_t)key_len);
    int total_words = 4 * (nr + 1);
    for (int i = nk; i < total_words; i++) {
        uint8_t t[4];
        memcpy(t, rk + (i - 1) * 4, 4);
        if (i % nk == 0) {
            uint8_t tmp = t[0];
            t[0] = AES_SBOX[t[1]] ^ RCON[i / nk - 1];
            t[1] = AES_SBOX[t[2]];
            t[2] = AES_SBOX[t[3]];
            t[3] = AES_SBOX[tmp];
        } else if (nk > 6 && i % nk == 4) {
            t[0] = AES_SBOX[t[0]]; t[1] = AES_SBOX[t[1]];
            t[2] = AES_SBOX[t[2]]; t[3] = AES_SBOX[t[3]];
        }
        for (int j = 0; j < 4; j++) rk[i * 4 + j] = rk[(i - nk) * 4 + j] ^ t[j];
    }
}

static void aes_encrypt_block_sw(const uint8_t rk[240], int nr, const uint8_t in[16], uint8_t out[16]) {
    uint8_t s[16];
    for (int i = 0; i < 16; i++) s[i] = in[i] ^ rk[i];
    for (int r = 1; r <= nr; r++) {
        uint8_t t[16];
        /* SubBytes + ShiftRows */
        t[0]  = AES_SBOX[s[0]];  t[1]  = AES_SBOX[s[5]];  t[2]  = AES_SBOX[s[10]]; t[3]  = AES_SBOX[s[15]];
        t[4]  = AES_SBOX[s[4]];  t[5]  = AES_SBOX[s[9]];  t[6]  = AES_SBOX[s[14]]; t[7]  = AES_SBOX[s[3]];
        t[8]  = AES_SBOX[s[8]];  t[9]  = AES_SBOX[s[13]]; t[10] = AES_SBOX[s[2]];  t[11] = AES_SBOX[s[7]];
        t[12] = AES_SBOX[s[12]]; t[13] = AES_SBOX[s[1]];  t[14] = AES_SBOX[s[6]];  t[15] = AES_SBOX[s[11]];
        const uint8_t *k = rk + r * 16;
        if (r < nr) {
            for (int c = 0; c < 4; c++) {
                uint8_t a0=t[c*4], a1=t[c*4+1], a2=t[c*4+2], a3=t[c*4+3];
                uint8_t x = a0 ^ a1 ^ a2 ^ a3;
                s[c*4+0] = a0 ^ x ^ aes_xtime(a0 ^ a1) ^ k[c*4+0];
                s[c*4+1] = a1 ^ x ^ aes_xtime(a1 ^ a2) ^ k[c*4+1];
                s[c*4+2] = a2 ^ x ^ aes_xtime(a2 ^ a3) ^ k[c*4+2];
                s[c*4+3] = a3 ^ x ^ aes_xtime(a3 ^ a0) ^ k[c*4+3];
            }
        } else {
            for (int i = 0; i < 16; i++) s[i] = t[i] ^ k[i];
        }
    }
    memcpy(out, s, 16);
}

static void ghash_mul_sw(uint8_t x[16], const uint8_t h[16]) {
    uint64_t z0 = 0, z1 = 0;
    uint64_t v0, v1;
    memcpy(&v0, h, 8); memcpy(&v1, h + 8, 8);
    v0 = __builtin_bswap64(v0);
    v1 = __builtin_bswap64(v1);
    for (int i = 0; i < 16; i++) {
        uint8_t byte = x[i];
        for (int b = 7; b >= 0; b--) {
            uint64_t mask = (uint64_t)-((int64_t)((byte >> b) & 1u));
            z0 ^= v0 & mask;
            z1 ^= v1 & mask;
            uint64_t lsb = (uint64_t)-((int64_t)(v1 & 1ULL));
            v1 = (v1 >> 1) | (v0 << 63);
            v0 = (v0 >> 1) ^ (0xe100000000000000ULL & lsb);
        }
    }
    z0 = __builtin_bswap64(z0);
    z1 = __builtin_bswap64(z1);
    memcpy(x, &z0, 8);
    memcpy(x + 8, &z1, 8);
}

static void ghash_update_sw(uint8_t y[16], const uint8_t h[16], const uint8_t *data, size_t len) {
    size_t off = 0;
    while (off + 16 <= len) {
        for (int i = 0; i < 16; i++) y[i] ^= data[off + i];
        ghash_mul_sw(y, h);
        off += 16;
    }
    if (off < len) {
        for (size_t i = 0; i < len - off; i++) y[i] ^= data[off + i];
        ghash_mul_sw(y, h);
    }
}

#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
static inline uint64_t grace_xgetbv0(void) {
    uint32_t eax = 0, edx = 0;
    __asm__ __volatile__("xgetbv" : "=a"(eax), "=d"(edx) : "c"(0));
    return ((uint64_t)edx << 32) | eax;
}

static int grace_has_aesni_pclmul(void) {
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    int ok = 0;
    /* PCLMULQDQ (bit 1), SSSE3 (bit 9), SSE4.1 (bit 19), AES-NI (bit 25) */
    const unsigned int need = (1u << 1) | (1u << 9) | (1u << 19) | (1u << 25);
    if (__get_cpuid(1, &eax, &ebx, &ecx, &edx) && ((ecx & need) == need)) ok = 1;
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
}

static int grace_has_avx512_f_bw_vl(void) {
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    int ok = 0;
    if (__get_cpuid(1, &eax, &ebx, &ecx, &edx) && (ecx & (1u << 27))) {
        if ((grace_xgetbv0() & 0xE6ULL) == 0xE6ULL) {
            const unsigned int need_ebx = (1u << 16) | (1u << 30) | (1u << 31); /* AVX512F|BW|VL */
            if (__get_cpuid_count(7, 0, &eax, &ebx, &ecx, &edx) && ((ebx & need_ebx) == need_ebx)) {
                ok = 1;
            }
        }
    }
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
}

static int grace_has_vaes_vpclmul512(void) {
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    int ok = 0;
    if (grace_has_aesni_pclmul() && grace_has_avx512_f_bw_vl()) {
        unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
        const unsigned int need_ecx = (1u << 9) | (1u << 10); /* VAES | VPCLMULQDQ */
        if (__get_cpuid_count(7, 0, &eax, &ebx, &ecx, &edx) && ((ecx & need_ecx) == need_ecx)) {
            ok = 1;
        }
    }
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
}

static int grace_has_avx512_ifma(void) {
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    int ok = 0;
    if (grace_has_avx512_f_bw_vl()) {
        unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
        if (__get_cpuid_count(7, 0, &eax, &ebx, &ecx, &edx) && (ebx & (1u << 21))) {
            ok = 1;
        }
    }
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
}

__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static inline __m128i aesni_128_assist(__m128i k, __m128i kg) {
    kg = _mm_shuffle_epi32(kg, 0xFF);
    k = _mm_xor_si128(k, _mm_slli_si128(k, 4));
    k = _mm_xor_si128(k, _mm_slli_si128(k, 4));
    k = _mm_xor_si128(k, _mm_slli_si128(k, 4));
    return _mm_xor_si128(k, kg);
}

__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static inline __m128i aesni_256_assist1(__m128i k1, __m128i kg) {
    kg = _mm_shuffle_epi32(kg, 0xFF);
    k1 = _mm_xor_si128(k1, _mm_slli_si128(k1, 4));
    k1 = _mm_xor_si128(k1, _mm_slli_si128(k1, 4));
    k1 = _mm_xor_si128(k1, _mm_slli_si128(k1, 4));
    return _mm_xor_si128(k1, kg);
}

__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static inline __m128i aesni_256_assist2(__m128i k1, __m128i k2) {
    __m128i kg = _mm_shuffle_epi32(_mm_aeskeygenassist_si128(k1, 0x00), 0xAA);
    k2 = _mm_xor_si128(k2, _mm_slli_si128(k2, 4));
    k2 = _mm_xor_si128(k2, _mm_slli_si128(k2, 4));
    k2 = _mm_xor_si128(k2, _mm_slli_si128(k2, 4));
    return _mm_xor_si128(k2, kg);
}

__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static void aesni_key_expand(const uint8_t *key, int key_len, __m128i rk[15], int *nr_out) {
    if (key_len == 16) {
        *nr_out = 10;
        rk[0]  = _mm_loadu_si128((const __m128i *)key);
        rk[1]  = aesni_128_assist(rk[0], _mm_aeskeygenassist_si128(rk[0], 0x01));
        rk[2]  = aesni_128_assist(rk[1], _mm_aeskeygenassist_si128(rk[1], 0x02));
        rk[3]  = aesni_128_assist(rk[2], _mm_aeskeygenassist_si128(rk[2], 0x04));
        rk[4]  = aesni_128_assist(rk[3], _mm_aeskeygenassist_si128(rk[3], 0x08));
        rk[5]  = aesni_128_assist(rk[4], _mm_aeskeygenassist_si128(rk[4], 0x10));
        rk[6]  = aesni_128_assist(rk[5], _mm_aeskeygenassist_si128(rk[5], 0x20));
        rk[7]  = aesni_128_assist(rk[6], _mm_aeskeygenassist_si128(rk[6], 0x40));
        rk[8]  = aesni_128_assist(rk[7], _mm_aeskeygenassist_si128(rk[7], 0x80));
        rk[9]  = aesni_128_assist(rk[8], _mm_aeskeygenassist_si128(rk[8], 0x1B));
        rk[10] = aesni_128_assist(rk[9], _mm_aeskeygenassist_si128(rk[9], 0x36));
    } else {
        *nr_out = 14;
        rk[0]  = _mm_loadu_si128((const __m128i *)key);
        rk[1]  = _mm_loadu_si128((const __m128i *)(key + 16));
        rk[2]  = aesni_256_assist1(rk[0], _mm_aeskeygenassist_si128(rk[1], 0x01));
        rk[3]  = aesni_256_assist2(rk[2], rk[1]);
        rk[4]  = aesni_256_assist1(rk[2], _mm_aeskeygenassist_si128(rk[3], 0x02));
        rk[5]  = aesni_256_assist2(rk[4], rk[3]);
        rk[6]  = aesni_256_assist1(rk[4], _mm_aeskeygenassist_si128(rk[5], 0x04));
        rk[7]  = aesni_256_assist2(rk[6], rk[5]);
        rk[8]  = aesni_256_assist1(rk[6], _mm_aeskeygenassist_si128(rk[7], 0x08));
        rk[9]  = aesni_256_assist2(rk[8], rk[7]);
        rk[10] = aesni_256_assist1(rk[8], _mm_aeskeygenassist_si128(rk[9], 0x10));
        rk[11] = aesni_256_assist2(rk[10], rk[9]);
        rk[12] = aesni_256_assist1(rk[10], _mm_aeskeygenassist_si128(rk[11], 0x20));
        rk[13] = aesni_256_assist2(rk[12], rk[11]);
        rk[14] = aesni_256_assist1(rk[12], _mm_aeskeygenassist_si128(rk[13], 0x40));
    }
}

__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static inline __m128i aesni_enc_block(const __m128i rk[15], int nr, __m128i x) {
    x = _mm_xor_si128(x, rk[0]);
    for (int r = 1; r < nr; r++) x = _mm_aesenc_si128(x, rk[r]);
    return _mm_aesenclast_si128(x, rk[nr]);
}

__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static inline __m128i ghash_reduce_pclmul(__m128i hi, __m128i lo) {
    /* Shift 256-bit (hi, lo) left by 1 bit to undo bit-reversal */
    __m128i c_lo = _mm_srli_epi64(lo, 63);
    __m128i c_hi = _mm_srli_epi64(hi, 63);
    lo = _mm_or_si128(_mm_slli_epi64(lo, 1), _mm_slli_si128(c_lo, 8));
    hi = _mm_or_si128(_mm_slli_epi64(hi, 1), _mm_or_si128(_mm_slli_si128(c_hi, 8), _mm_srli_si128(c_lo, 8)));

    /* Phase 1: fold low 64 bits of `lo` into high 64 bits of `lo` */
    __m128i f1 = _mm_slli_epi64(lo, 63);
    __m128i f2 = _mm_slli_epi64(lo, 62);
    __m128i f3 = _mm_slli_epi64(lo, 57);
    lo = _mm_xor_si128(lo, _mm_slli_si128(_mm_xor_si128(_mm_xor_si128(f1, f2), f3), 8));

    /* Phase 2: 128-bit right shifts of `lo` by 0, 1, 2, 7 XORed into `hi` */
    __m128i r1 = _mm_or_si128(_mm_srli_epi64(lo, 1), _mm_srli_si128(_mm_slli_epi64(lo, 63), 8));
    __m128i r2 = _mm_or_si128(_mm_srli_epi64(lo, 2), _mm_srli_si128(_mm_slli_epi64(lo, 62), 8));
    __m128i r7 = _mm_or_si128(_mm_srli_epi64(lo, 7), _mm_srli_si128(_mm_slli_epi64(lo, 57), 8));
    return _mm_xor_si128(_mm_xor_si128(hi, lo), _mm_xor_si128(_mm_xor_si128(r1, r2), r7));
}

__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static inline __m128i ghash_mul_pclmul(__m128i a, __m128i b) {
    __m128i t0 = _mm_clmulepi64_si128(a, b, 0x00);
    __m128i t1 = _mm_clmulepi64_si128(a, b, 0x11);
    __m128i a_x = _mm_xor_si128(a, _mm_srli_si128(a, 8));
    __m128i b_x = _mm_xor_si128(b, _mm_srli_si128(b, 8));
    __m128i t2 = _mm_xor_si128(_mm_clmulepi64_si128(a_x, b_x, 0x00), _mm_xor_si128(t0, t1));
    __m128i lo = _mm_xor_si128(t0, _mm_slli_si128(t2, 8));
    __m128i hi = _mm_xor_si128(t1, _mm_srli_si128(t2, 8));
    return ghash_reduce_pclmul(hi, lo);
}

/* 2-slot thread-local expanded AES-GCM key + H^1..H^16 cache (hits 100% for TLS rx+tx!) */
typedef struct {
    uint8_t key[32];
    int key_len;
    int nr;
    int valid;
    __m128i rk[15];
    __m128i h_pow[16];    /* h_pow[k-1] = H^k (k = 1..16) */
    __m128i h_pow_x[16];  /* lo64 ^ hi64 for Karatsuba */
} GraceAesGcmKeyCache;

static _Thread_local GraceAesGcmKeyCache g_aes_gcm_cache[2];
static _Thread_local int g_aes_gcm_cache_next = 0;

__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static const GraceAesGcmKeyCache *grace_aes_gcm_get_key(const uint8_t *key, int key_len) {
    for (int i = 0; i < 2; i++) {
        GraceAesGcmKeyCache *c = &g_aes_gcm_cache[i];
        if (c->valid && c->key_len == key_len && memcmp(c->key, key, (size_t)key_len) == 0) {
            return c;
        }
    }
    int slot = g_aes_gcm_cache_next & 1;
    g_aes_gcm_cache_next = slot ^ 1;
    GraceAesGcmKeyCache *c = &g_aes_gcm_cache[slot];
    memcpy(c->key, key, (size_t)key_len);
    c->key_len = key_len;
    aesni_key_expand(key, key_len, c->rk, &c->nr);
    const __m128i BSWAP = _mm_setr_epi8(15,14,13,12,11,10,9,8,7,6,5,4,3,2,1,0);
    __m128i H = _mm_shuffle_epi8(aesni_enc_block(c->rk, c->nr, _mm_setzero_si128()), BSWAP);
    c->h_pow[0] = H;
    c->h_pow_x[0] = _mm_xor_si128(H, _mm_shuffle_epi32(H, 0x4E));
    for (int k = 1; k < 16; k++) {
        __m128i hk = ghash_mul_pclmul(c->h_pow[k - 1], H);
        c->h_pow[k] = hk;
        c->h_pow_x[k] = _mm_xor_si128(hk, _mm_shuffle_epi32(hk, 0x4E));
    }
    c->valid = 1;
    return c;
}

/* Aggregated N-block (4 or 8) Karatsuba PCLMULQDQ GHASH with 1 polynomial reduction */
__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static inline __m128i ghash_agg4_pclmul(__m128i Y, __m128i b0, __m128i b1, __m128i b2, __m128i b3, const GraceAesGcmKeyCache *kc) {
    b0 = _mm_xor_si128(b0, Y);
    __m128i t0 = _mm_clmulepi64_si128(b0, kc->h_pow[3], 0x00);
    __m128i t1 = _mm_clmulepi64_si128(b0, kc->h_pow[3], 0x11);
    __m128i tm = _mm_clmulepi64_si128(_mm_xor_si128(b0, _mm_shuffle_epi32(b0, 0x4E)), kc->h_pow_x[3], 0x00);

    t0 = _mm_xor_si128(t0, _mm_clmulepi64_si128(b1, kc->h_pow[2], 0x00));
    t1 = _mm_xor_si128(t1, _mm_clmulepi64_si128(b1, kc->h_pow[2], 0x11));
    tm = _mm_xor_si128(tm, _mm_clmulepi64_si128(_mm_xor_si128(b1, _mm_shuffle_epi32(b1, 0x4E)), kc->h_pow_x[2], 0x00));

    t0 = _mm_xor_si128(t0, _mm_clmulepi64_si128(b2, kc->h_pow[1], 0x00));
    t1 = _mm_xor_si128(t1, _mm_clmulepi64_si128(b2, kc->h_pow[1], 0x11));
    tm = _mm_xor_si128(tm, _mm_clmulepi64_si128(_mm_xor_si128(b2, _mm_shuffle_epi32(b2, 0x4E)), kc->h_pow_x[1], 0x00));

    t0 = _mm_xor_si128(t0, _mm_clmulepi64_si128(b3, kc->h_pow[0], 0x00));
    t1 = _mm_xor_si128(t1, _mm_clmulepi64_si128(b3, kc->h_pow[0], 0x11));
    tm = _mm_xor_si128(tm, _mm_clmulepi64_si128(_mm_xor_si128(b3, _mm_shuffle_epi32(b3, 0x4E)), kc->h_pow_x[0], 0x00));

    __m128i t2 = _mm_xor_si128(tm, _mm_xor_si128(t0, t1));
    __m128i lo = _mm_xor_si128(t0, _mm_slli_si128(t2, 8));
    __m128i hi = _mm_xor_si128(t1, _mm_srli_si128(t2, 8));
    return ghash_reduce_pclmul(hi, lo);
}

__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static inline __m128i ghash_agg8_pclmul(__m128i Y, const __m128i b[8], const GraceAesGcmKeyCache *kc) {
    __m128i a0 = _mm_xor_si128(b[0], Y);
    __m128i t0 = _mm_clmulepi64_si128(a0, kc->h_pow[7], 0x00);
    __m128i t1 = _mm_clmulepi64_si128(a0, kc->h_pow[7], 0x11);
    __m128i tm = _mm_clmulepi64_si128(_mm_xor_si128(a0, _mm_shuffle_epi32(a0, 0x4E)), kc->h_pow_x[7], 0x00);
    for (int k = 1; k < 8; k++) {
        __m128i bk = b[k];
        t0 = _mm_xor_si128(t0, _mm_clmulepi64_si128(bk, kc->h_pow[7 - k], 0x00));
        t1 = _mm_xor_si128(t1, _mm_clmulepi64_si128(bk, kc->h_pow[7 - k], 0x11));
        tm = _mm_xor_si128(tm, _mm_clmulepi64_si128(_mm_xor_si128(bk, _mm_shuffle_epi32(bk, 0x4E)), kc->h_pow_x[7 - k], 0x00));
    }
    __m128i t2 = _mm_xor_si128(tm, _mm_xor_si128(t0, t1));
    __m128i lo = _mm_xor_si128(t0, _mm_slli_si128(t2, 8));
    __m128i hi = _mm_xor_si128(t1, _mm_srli_si128(t2, 8));
    return ghash_reduce_pclmul(hi, lo);
}

/* Clang 18-19 requires explicit `evex512` alongside `avx512f` for 512-bit ZMM intrinsics. */
#if defined(__clang__) && (__clang_major__ == 18 || __clang_major__ == 19)
#define GRACE_TGT_VAES512         __attribute__((target("vaes,vpclmulqdq,avx512f,avx512vl,avx512bw,evex512,aes,pclmul,sse4.1,ssse3")))
#define GRACE_TGT_AVX512          __attribute__((target("avx512f,avx512bw,avx512vl,evex512")))
#define GRACE_TGT_IFMA512         __attribute__((target("avx512f,avx512vl,avx512bw,avx512ifma,evex512")))
#define GRACE_TGT_IFMA512_NOINLINE __attribute__((noinline, target("avx512f,avx512vl,avx512bw,avx512ifma,evex512")))
#else
#define GRACE_TGT_VAES512         __attribute__((target("vaes,vpclmulqdq,avx512f,avx512vl,avx512bw,aes,pclmul,sse4.1,ssse3")))
#define GRACE_TGT_AVX512          __attribute__((target("avx512f,avx512bw,avx512vl")))
#define GRACE_TGT_IFMA512         __attribute__((target("avx512f,avx512vl,avx512bw,avx512ifma")))
#define GRACE_TGT_IFMA512_NOINLINE __attribute__((noinline, target("avx512f,avx512vl,avx512bw,avx512ifma")))
#endif

/* 16-block/iter (256 B) AVX-512 VAES + VPCLMULQDQ AES-GCM (~25-40 GB/s on Zen 5!) */
GRACE_TGT_VAES512
static inline __m128i zmm_hxor128(__m512i v) {
    __m256i lo = _mm512_castsi512_si256(v);
    __m256i hi = _mm512_extracti64x4_epi64(v, 1);
    __m256i x = _mm256_xor_si256(lo, hi);
    return _mm_xor_si128(_mm256_castsi256_si128(x), _mm256_extracti128_si256(x, 1));
}

GRACE_TGT_VAES512
static void aes_gcm_crypt_vaes512(
    const GraceAesGcmKeyCache *kc,
    const uint8_t nonce[12],
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, uint8_t *out, size_t len,
    uint8_t tag[16], int is_encrypt
) {
    const __m128i BSWAP = _mm_setr_epi8(15,14,13,12,11,10,9,8,7,6,5,4,3,2,1,0);
    const __m512i BSWAP512 = _mm512_broadcast_i32x4(BSWAP);
    const __m128i SHUF_CTR = _mm_setr_epi8(0,1,2,3, 4,5,6,7, 8,9,10,11, 15,14,13,12);
    const __m512i SHUF_CTR512 = _mm512_broadcast_i32x4(SHUF_CTR);
    const int nr = kc->nr;
    const __m128i *rk = kc->rk;
    const __m128i H = kc->h_pow[0];

    uint8_t j0_bytes[16];
    memcpy(j0_bytes, nonce, 12);
    j0_bytes[12] = 0; j0_bytes[13] = 0; j0_bytes[14] = 0; j0_bytes[15] = 1;
    __m128i J0 = _mm_loadu_si128((const __m128i *)j0_bytes);
    __m128i tag_mask = aesni_enc_block(rk, nr, J0);

    /* GHASH AAD */
    __m128i Y = _mm_setzero_si128();
    size_t off = 0;
    while (off + 16 <= aad_len) {
        __m128i blk = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(aad + off)), BSWAP);
        Y = ghash_mul_pclmul(_mm_xor_si128(Y, blk), H);
        off += 16;
    }
    if (off < aad_len) {
        uint8_t pad[16]; memset(pad, 0, 16);
        memcpy(pad, aad + off, aad_len - off);
        Y = ghash_mul_pclmul(_mm_xor_si128(Y, _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)pad), BSWAP)), H);
    }

    uint32_t ctr = 2;
    off = 0;
    if (len >= 256) {
        __m512i rk512[15];
        for (int r = 0; r <= nr; r++) rk512[r] = _mm512_broadcast_i32x4(rk[r]);

        /* Pack H^16..H^1 and Karatsuba xors into 4+4 ZMMs */
        __m512i hp0 = _mm512_inserti32x4(_mm512_inserti32x4(_mm512_inserti32x4(_mm512_castsi128_si512(kc->h_pow[15]), kc->h_pow[14], 1), kc->h_pow[13], 2), kc->h_pow[12], 3);
        __m512i hp1 = _mm512_inserti32x4(_mm512_inserti32x4(_mm512_inserti32x4(_mm512_castsi128_si512(kc->h_pow[11]), kc->h_pow[10], 1), kc->h_pow[9],  2), kc->h_pow[8],  3);
        __m512i hp2 = _mm512_inserti32x4(_mm512_inserti32x4(_mm512_inserti32x4(_mm512_castsi128_si512(kc->h_pow[7]),  kc->h_pow[6],  1), kc->h_pow[5],  2), kc->h_pow[4],  3);
        __m512i hp3 = _mm512_inserti32x4(_mm512_inserti32x4(_mm512_inserti32x4(_mm512_castsi128_si512(kc->h_pow[3]),  kc->h_pow[2],  1), kc->h_pow[1],  2), kc->h_pow[0],  3);

        __m512i hx0 = _mm512_inserti32x4(_mm512_inserti32x4(_mm512_inserti32x4(_mm512_castsi128_si512(kc->h_pow_x[15]), kc->h_pow_x[14], 1), kc->h_pow_x[13], 2), kc->h_pow_x[12], 3);
        __m512i hx1 = _mm512_inserti32x4(_mm512_inserti32x4(_mm512_inserti32x4(_mm512_castsi128_si512(kc->h_pow_x[11]), kc->h_pow_x[10], 1), kc->h_pow_x[9],  2), kc->h_pow_x[8],  3);
        __m512i hx2 = _mm512_inserti32x4(_mm512_inserti32x4(_mm512_inserti32x4(_mm512_castsi128_si512(kc->h_pow_x[7]),  kc->h_pow_x[6],  1), kc->h_pow_x[5],  2), kc->h_pow_x[4],  3);
        __m512i hx3 = _mm512_inserti32x4(_mm512_inserti32x4(_mm512_inserti32x4(_mm512_castsi128_si512(kc->h_pow_x[3]),  kc->h_pow_x[2],  1), kc->h_pow_x[1],  2), kc->h_pow_x[0],  3);

        uint8_t nbase_b[16];
        memcpy(nbase_b, nonce, 12);
        nbase_b[12] = 0; nbase_b[13] = 0; nbase_b[14] = 0; nbase_b[15] = 0;
        __m512i nbase = _mm512_broadcast_i32x4(_mm_loadu_si128((const __m128i *)nbase_b));
        __m512i c0 = _mm512_add_epi32(nbase, _mm512_setr_epi32(0,0,0,2,  0,0,0,3,  0,0,0,4,  0,0,0,5));
        __m512i c1 = _mm512_add_epi32(nbase, _mm512_setr_epi32(0,0,0,6,  0,0,0,7,  0,0,0,8,  0,0,0,9));
        __m512i c2 = _mm512_add_epi32(nbase, _mm512_setr_epi32(0,0,0,10, 0,0,0,11, 0,0,0,12, 0,0,0,13));
        __m512i c3 = _mm512_add_epi32(nbase, _mm512_setr_epi32(0,0,0,14, 0,0,0,15, 0,0,0,16, 0,0,0,17));
        const __m512i inc16 = _mm512_setr_epi32(0,0,0,16, 0,0,0,16, 0,0,0,16, 0,0,0,16);

        while (off + 256 <= len) {
            __m512i s0 = _mm512_xor_si512(_mm512_shuffle_epi8(c0, SHUF_CTR512), rk512[0]);
            __m512i s1 = _mm512_xor_si512(_mm512_shuffle_epi8(c1, SHUF_CTR512), rk512[0]);
            __m512i s2 = _mm512_xor_si512(_mm512_shuffle_epi8(c2, SHUF_CTR512), rk512[0]);
            __m512i s3 = _mm512_xor_si512(_mm512_shuffle_epi8(c3, SHUF_CTR512), rk512[0]);
            c0 = _mm512_add_epi32(c0, inc16);
            c1 = _mm512_add_epi32(c1, inc16);
            c2 = _mm512_add_epi32(c2, inc16);
            c3 = _mm512_add_epi32(c3, inc16);

            if (nr == 10) {
                #define VAES_R(r) do { \
                    __m512i kr = rk512[r]; \
                    s0 = _mm512_aesenc_epi128(s0, kr); s1 = _mm512_aesenc_epi128(s1, kr); \
                    s2 = _mm512_aesenc_epi128(s2, kr); s3 = _mm512_aesenc_epi128(s3, kr); \
                } while (0)
                VAES_R(1); VAES_R(2); VAES_R(3); VAES_R(4); VAES_R(5);
                VAES_R(6); VAES_R(7); VAES_R(8); VAES_R(9);
                #undef VAES_R
                s0 = _mm512_aesenclast_epi128(s0, rk512[10]);
                s1 = _mm512_aesenclast_epi128(s1, rk512[10]);
                s2 = _mm512_aesenclast_epi128(s2, rk512[10]);
                s3 = _mm512_aesenclast_epi128(s3, rk512[10]);
            } else {
                for (int r = 1; r < nr; r++) {
                    __m512i kr = rk512[r];
                    s0 = _mm512_aesenc_epi128(s0, kr); s1 = _mm512_aesenc_epi128(s1, kr);
                    s2 = _mm512_aesenc_epi128(s2, kr); s3 = _mm512_aesenc_epi128(s3, kr);
                }
                __m512i kl = rk512[nr];
                s0 = _mm512_aesenclast_epi128(s0, kl); s1 = _mm512_aesenclast_epi128(s1, kl);
                s2 = _mm512_aesenclast_epi128(s2, kl); s3 = _mm512_aesenclast_epi128(s3, kl);
            }

            __m512i i0 = _mm512_loadu_si512((const void *)(in + off + 0));
            __m512i i1 = _mm512_loadu_si512((const void *)(in + off + 64));
            __m512i i2 = _mm512_loadu_si512((const void *)(in + off + 128));
            __m512i i3 = _mm512_loadu_si512((const void *)(in + off + 192));
            __m512i o0 = _mm512_xor_si512(i0, s0);
            __m512i o1 = _mm512_xor_si512(i1, s1);
            __m512i o2 = _mm512_xor_si512(i2, s2);
            __m512i o3 = _mm512_xor_si512(i3, s3);
            _mm512_storeu_si512((void *)(out + off + 0),   o0);
            _mm512_storeu_si512((void *)(out + off + 64),  o1);
            _mm512_storeu_si512((void *)(out + off + 128), o2);
            _mm512_storeu_si512((void *)(out + off + 192), o3);

            __m512i z0 = _mm512_shuffle_epi8(is_encrypt ? o0 : i0, BSWAP512);
            __m512i z1 = _mm512_shuffle_epi8(is_encrypt ? o1 : i1, BSWAP512);
            __m512i z2 = _mm512_shuffle_epi8(is_encrypt ? o2 : i2, BSWAP512);
            __m512i z3 = _mm512_shuffle_epi8(is_encrypt ? o3 : i3, BSWAP512);
            z0 = _mm512_xor_si512(z0, _mm512_zextsi128_si512(Y));

            __m512i T0 = _mm512_clmulepi64_epi128(z0, hp0, 0x00);
            __m512i T1 = _mm512_clmulepi64_epi128(z0, hp0, 0x11);
            __m512i TM = _mm512_clmulepi64_epi128(_mm512_xor_si512(z0, _mm512_shuffle_epi32(z0, 0x4E)), hx0, 0x00);

            T0 = _mm512_xor_si512(T0, _mm512_clmulepi64_epi128(z1, hp1, 0x00));
            T1 = _mm512_xor_si512(T1, _mm512_clmulepi64_epi128(z1, hp1, 0x11));
            TM = _mm512_xor_si512(TM, _mm512_clmulepi64_epi128(_mm512_xor_si512(z1, _mm512_shuffle_epi32(z1, 0x4E)), hx1, 0x00));

            T0 = _mm512_xor_si512(T0, _mm512_clmulepi64_epi128(z2, hp2, 0x00));
            T1 = _mm512_xor_si512(T1, _mm512_clmulepi64_epi128(z2, hp2, 0x11));
            TM = _mm512_xor_si512(TM, _mm512_clmulepi64_epi128(_mm512_xor_si512(z2, _mm512_shuffle_epi32(z2, 0x4E)), hx2, 0x00));

            T0 = _mm512_xor_si512(T0, _mm512_clmulepi64_epi128(z3, hp3, 0x00));
            T1 = _mm512_xor_si512(T1, _mm512_clmulepi64_epi128(z3, hp3, 0x11));
            TM = _mm512_xor_si512(TM, _mm512_clmulepi64_epi128(_mm512_xor_si512(z3, _mm512_shuffle_epi32(z3, 0x4E)), hx3, 0x00));

            __m128i t0 = zmm_hxor128(T0);
            __m128i t1 = zmm_hxor128(T1);
            __m128i tm = zmm_hxor128(TM);
            __m128i t2 = _mm_xor_si128(tm, _mm_xor_si128(t0, t1));
            __m128i lo = _mm_xor_si128(t0, _mm_slli_si128(t2, 8));
            __m128i hi = _mm_xor_si128(t1, _mm_srli_si128(t2, 8));
            Y = ghash_reduce_pclmul(hi, lo);

            ctr += 16;
            off += 256;
        }
    }

    /* Remaining 64-byte chunks (4-way AES-NI + 4-way aggregated Karatsuba GHASH) */
    uint8_t nbase_b[16];
    memcpy(nbase_b, nonce, 12);
    nbase_b[12] = 0; nbase_b[13] = 0; nbase_b[14] = 0; nbase_b[15] = 0;
    __m128i nbase128 = _mm_loadu_si128((const __m128i *)nbase_b);
    while (off + 64 <= len) {
        __m128i s0 = _mm_xor_si128(_mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr+0))), SHUF_CTR), rk[0]);
        __m128i s1 = _mm_xor_si128(_mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr+1))), SHUF_CTR), rk[0]);
        __m128i s2 = _mm_xor_si128(_mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr+2))), SHUF_CTR), rk[0]);
        __m128i s3 = _mm_xor_si128(_mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr+3))), SHUF_CTR), rk[0]);
        ctr += 4;
        for (int r = 1; r < nr; r++) {
            __m128i kr = rk[r];
            s0 = _mm_aesenc_si128(s0, kr); s1 = _mm_aesenc_si128(s1, kr);
            s2 = _mm_aesenc_si128(s2, kr); s3 = _mm_aesenc_si128(s3, kr);
        }
        __m128i kl = rk[nr];
        s0 = _mm_aesenclast_si128(s0, kl); s1 = _mm_aesenclast_si128(s1, kl);
        s2 = _mm_aesenclast_si128(s2, kl); s3 = _mm_aesenclast_si128(s3, kl);

        __m128i i0 = _mm_loadu_si128((const __m128i *)(in + off + 0));
        __m128i i1 = _mm_loadu_si128((const __m128i *)(in + off + 16));
        __m128i i2 = _mm_loadu_si128((const __m128i *)(in + off + 32));
        __m128i i3 = _mm_loadu_si128((const __m128i *)(in + off + 48));
        __m128i o0 = _mm_xor_si128(i0, s0);
        __m128i o1 = _mm_xor_si128(i1, s1);
        __m128i o2 = _mm_xor_si128(i2, s2);
        __m128i o3 = _mm_xor_si128(i3, s3);
        _mm_storeu_si128((__m128i *)(out + off + 0),  o0);
        _mm_storeu_si128((__m128i *)(out + off + 16), o1);
        _mm_storeu_si128((__m128i *)(out + off + 32), o2);
        _mm_storeu_si128((__m128i *)(out + off + 48), o3);

        Y = ghash_agg4_pclmul(Y,
            _mm_shuffle_epi8(is_encrypt ? o0 : i0, BSWAP),
            _mm_shuffle_epi8(is_encrypt ? o1 : i1, BSWAP),
            _mm_shuffle_epi8(is_encrypt ? o2 : i2, BSWAP),
            _mm_shuffle_epi8(is_encrypt ? o3 : i3, BSWAP), kc);
        off += 64;
    }
    while (off < len) {
        __m128i cbv = _mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr++))), SHUF_CTR);
        __m128i ks = aesni_enc_block(rk, nr, cbv);
        size_t chunk = len - off;
        if (chunk >= 16) {
            __m128i iv = _mm_loadu_si128((const __m128i *)(in + off));
            __m128i ov = _mm_xor_si128(iv, ks);
            _mm_storeu_si128((__m128i *)(out + off), ov);
            Y = ghash_mul_pclmul(_mm_xor_si128(Y, _mm_shuffle_epi8(is_encrypt ? ov : iv, BSWAP)), H);
            off += 16;
        } else {
            uint8_t ksb[16], pad[16];
            _mm_storeu_si128((__m128i *)ksb, ks);
            memset(pad, 0, 16);
            for (size_t j = 0; j < chunk; j++) {
                uint8_t ib = in[off + j];
                uint8_t ob = ib ^ ksb[j];
                out[off + j] = ob;
                pad[j] = is_encrypt ? ob : ib;
            }
            Y = ghash_mul_pclmul(_mm_xor_si128(Y, _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)pad), BSWAP)), H);
            off += chunk;
        }
    }

    __m128i len_blk = _mm_set_epi64x((long long)((uint64_t)aad_len * 8ULL), (long long)((uint64_t)len * 8ULL));
    Y = ghash_mul_pclmul(_mm_xor_si128(Y, len_blk), H);
    __m128i final_tag = _mm_xor_si128(_mm_shuffle_epi8(Y, BSWAP), tag_mask);
    _mm_storeu_si128((__m128i *)tag, final_tag);
}

/* 8-block/iter (128 B) AES-NI + aggregated Karatsuba PCLMULQDQ (fallback for non-VAES x86_64) */
__attribute__((target("aes,pclmul,sse4.1,ssse3")))
static void aes_gcm_crypt_aesni(
    const GraceAesGcmKeyCache *kc,
    const uint8_t nonce[12],
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, uint8_t *out, size_t len,
    uint8_t tag[16], int is_encrypt
) {
    const __m128i BSWAP = _mm_setr_epi8(15,14,13,12,11,10,9,8,7,6,5,4,3,2,1,0);
    const __m128i SHUF_CTR = _mm_setr_epi8(0,1,2,3, 4,5,6,7, 8,9,10,11, 15,14,13,12);
    const int nr = kc->nr;
    const __m128i *rk = kc->rk;
    const __m128i H = kc->h_pow[0];

    uint8_t j0_bytes[16];
    memcpy(j0_bytes, nonce, 12);
    j0_bytes[12] = 0; j0_bytes[13] = 0; j0_bytes[14] = 0; j0_bytes[15] = 1;
    __m128i J0 = _mm_loadu_si128((const __m128i *)j0_bytes);
    __m128i tag_mask = aesni_enc_block(rk, nr, J0);

    __m128i Y = _mm_setzero_si128();
    size_t off = 0;
    while (off + 16 <= aad_len) {
        __m128i blk = _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)(aad + off)), BSWAP);
        Y = ghash_mul_pclmul(_mm_xor_si128(Y, blk), H);
        off += 16;
    }
    if (off < aad_len) {
        uint8_t pad[16]; memset(pad, 0, 16);
        memcpy(pad, aad + off, aad_len - off);
        Y = ghash_mul_pclmul(_mm_xor_si128(Y, _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)pad), BSWAP)), H);
    }

    uint8_t nbase_b[16];
    memcpy(nbase_b, nonce, 12);
    nbase_b[12] = 0; nbase_b[13] = 0; nbase_b[14] = 0; nbase_b[15] = 0;
    __m128i nbase128 = _mm_loadu_si128((const __m128i *)nbase_b);

    uint32_t ctr = 2;
    off = 0;
    while (off + 128 <= len) {
        __m128i s[8];
        for (int k = 0; k < 8; k++) {
            s[k] = _mm_xor_si128(_mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr + (uint32_t)k))), SHUF_CTR), rk[0]);
        }
        ctr += 8;
        for (int r = 1; r < nr; r++) {
            __m128i kr = rk[r];
            for (int k = 0; k < 8; k++) s[k] = _mm_aesenc_si128(s[k], kr);
        }
        __m128i kl = rk[nr];
        __m128i g[8];
        for (int k = 0; k < 8; k++) {
            s[k] = _mm_aesenclast_si128(s[k], kl);
            __m128i iv = _mm_loadu_si128((const __m128i *)(in + off + (size_t)k * 16));
            __m128i ov = _mm_xor_si128(iv, s[k]);
            _mm_storeu_si128((__m128i *)(out + off + (size_t)k * 16), ov);
            g[k] = _mm_shuffle_epi8(is_encrypt ? ov : iv, BSWAP);
        }
        Y = ghash_agg8_pclmul(Y, g, kc);
        off += 128;
    }
    while (off + 64 <= len) {
        __m128i s0 = _mm_xor_si128(_mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr+0))), SHUF_CTR), rk[0]);
        __m128i s1 = _mm_xor_si128(_mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr+1))), SHUF_CTR), rk[0]);
        __m128i s2 = _mm_xor_si128(_mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr+2))), SHUF_CTR), rk[0]);
        __m128i s3 = _mm_xor_si128(_mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr+3))), SHUF_CTR), rk[0]);
        ctr += 4;
        for (int r = 1; r < nr; r++) {
            __m128i kr = rk[r];
            s0 = _mm_aesenc_si128(s0, kr); s1 = _mm_aesenc_si128(s1, kr);
            s2 = _mm_aesenc_si128(s2, kr); s3 = _mm_aesenc_si128(s3, kr);
        }
        __m128i kl = rk[nr];
        s0 = _mm_aesenclast_si128(s0, kl); s1 = _mm_aesenclast_si128(s1, kl);
        s2 = _mm_aesenclast_si128(s2, kl); s3 = _mm_aesenclast_si128(s3, kl);

        __m128i i0 = _mm_loadu_si128((const __m128i *)(in + off + 0));
        __m128i i1 = _mm_loadu_si128((const __m128i *)(in + off + 16));
        __m128i i2 = _mm_loadu_si128((const __m128i *)(in + off + 32));
        __m128i i3 = _mm_loadu_si128((const __m128i *)(in + off + 48));
        __m128i o0 = _mm_xor_si128(i0, s0);
        __m128i o1 = _mm_xor_si128(i1, s1);
        __m128i o2 = _mm_xor_si128(i2, s2);
        __m128i o3 = _mm_xor_si128(i3, s3);
        _mm_storeu_si128((__m128i *)(out + off + 0),  o0);
        _mm_storeu_si128((__m128i *)(out + off + 16), o1);
        _mm_storeu_si128((__m128i *)(out + off + 32), o2);
        _mm_storeu_si128((__m128i *)(out + off + 48), o3);

        Y = ghash_agg4_pclmul(Y,
            _mm_shuffle_epi8(is_encrypt ? o0 : i0, BSWAP),
            _mm_shuffle_epi8(is_encrypt ? o1 : i1, BSWAP),
            _mm_shuffle_epi8(is_encrypt ? o2 : i2, BSWAP),
            _mm_shuffle_epi8(is_encrypt ? o3 : i3, BSWAP), kc);
        off += 64;
    }
    while (off < len) {
        __m128i cbv = _mm_shuffle_epi8(_mm_add_epi32(nbase128, _mm_setr_epi32(0,0,0,(int)(ctr++))), SHUF_CTR);
        __m128i ks = aesni_enc_block(rk, nr, cbv);
        size_t chunk = len - off;
        if (chunk >= 16) {
            __m128i iv = _mm_loadu_si128((const __m128i *)(in + off));
            __m128i ov = _mm_xor_si128(iv, ks);
            _mm_storeu_si128((__m128i *)(out + off), ov);
            Y = ghash_mul_pclmul(_mm_xor_si128(Y, _mm_shuffle_epi8(is_encrypt ? ov : iv, BSWAP)), H);
            off += 16;
        } else {
            uint8_t ksb[16], pad[16];
            _mm_storeu_si128((__m128i *)ksb, ks);
            memset(pad, 0, 16);
            for (size_t j = 0; j < chunk; j++) {
                uint8_t ib = in[off + j];
                uint8_t ob = ib ^ ksb[j];
                out[off + j] = ob;
                pad[j] = is_encrypt ? ob : ib;
            }
            Y = ghash_mul_pclmul(_mm_xor_si128(Y, _mm_shuffle_epi8(_mm_loadu_si128((const __m128i *)pad), BSWAP)), H);
            off += chunk;
        }
    }

    __m128i len_blk = _mm_set_epi64x((long long)((uint64_t)aad_len * 8ULL), (long long)((uint64_t)len * 8ULL));
    Y = ghash_mul_pclmul(_mm_xor_si128(Y, len_blk), H);
    __m128i final_tag = _mm_xor_si128(_mm_shuffle_epi8(Y, BSWAP), tag_mask);
    _mm_storeu_si128((__m128i *)tag, final_tag);
}
#endif

static void aes_gcm_crypt_sw(
    const uint8_t *key, int key_len,
    const uint8_t nonce[12],
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, uint8_t *out, size_t len,
    uint8_t tag[16], int is_encrypt
) {
    uint8_t rk[240];
    int nr = 10;
    aes_key_expand_sw(key, key_len, rk, &nr);
    uint8_t zero[16], H[16];
    memset(zero, 0, 16);
    aes_encrypt_block_sw(rk, nr, zero, H);

    uint8_t j0[16], tag_mask[16];
    memcpy(j0, nonce, 12); j0[12]=0; j0[13]=0; j0[14]=0; j0[15]=1;
    aes_encrypt_block_sw(rk, nr, j0, tag_mask);

    uint8_t Y[16]; memset(Y, 0, 16);
    ghash_update_sw(Y, H, aad, aad_len);

    uint32_t ctr = 2;
    size_t off = 0;
    while (off < len) {
        uint8_t cb[16], ks[16];
        memcpy(cb, nonce, 12);
        uint32_t be = __builtin_bswap32(ctr++);
        memcpy(cb + 12, &be, 4);
        aes_encrypt_block_sw(rk, nr, cb, ks);
        size_t chunk = len - off;
        if (chunk > 16) chunk = 16;
        uint8_t ct_blk[16]; memset(ct_blk, 0, 16);
        for (size_t i = 0; i < chunk; i++) {
            uint8_t ib = in[off + i];
            uint8_t ob = ib ^ ks[i];
            out[off + i] = ob;
            ct_blk[i] = is_encrypt ? ob : ib;
        }
        for (int i = 0; i < 16; i++) Y[i] ^= ct_blk[i];
        ghash_mul_sw(Y, H);
        off += chunk;
    }

    uint8_t len_blk[16];
    uint64_t ab = __builtin_bswap64((uint64_t)aad_len * 8ULL);
    uint64_t cb_bits = __builtin_bswap64((uint64_t)len * 8ULL);
    memcpy(len_blk, &ab, 8);
    memcpy(len_blk + 8, &cb_bits, 8);
    for (int i = 0; i < 16; i++) Y[i] ^= len_blk[i];
    ghash_mul_sw(Y, H);
    for (int i = 0; i < 16; i++) tag[i] = Y[i] ^ tag_mask[i];
}

static void grace_aes_gcm_core(
    const uint8_t *key, int key_len,
    const uint8_t nonce[12],
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, uint8_t *out, size_t len,
    uint8_t tag[16], int is_encrypt
) {
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
    if (grace_has_vaes_vpclmul512()) {
        const GraceAesGcmKeyCache *kc = grace_aes_gcm_get_key(key, key_len);
        aes_gcm_crypt_vaes512(kc, nonce, aad, aad_len, in, out, len, tag, is_encrypt);
        return;
    }
    if (grace_has_aesni_pclmul()) {
        const GraceAesGcmKeyCache *kc = grace_aes_gcm_get_key(key, key_len);
        aes_gcm_crypt_aesni(kc, nonce, aad, aad_len, in, out, len, tag, is_encrypt);
        return;
    }
#endif
    aes_gcm_crypt_sw(key, key_len, nonce, aad, aad_len, in, out, len, tag, is_encrypt);
}

GraceBytes *grace_crypto_aes_gcm_seal(GraceBytes *key, GraceBytes *nonce, GraceBytes *aad, GraceBytes *pt) {
    if (!key || !nonce || (key->len != 16 && key->len != 32) || nonce->len != 12) {
        grace_trap("invalid_input", "AES-GCM requires 16/32-byte key and 12-byte nonce");
    }
    size_t plen = pt ? (size_t)pt->len : 0;
    GraceBytes *out = grace_bytes_with_capacity((int64_t)(plen + 16));
    out->len = (int64_t)(plen + 16);
    grace_aes_gcm_core(
        key->data, (int)key->len, nonce->data,
        (aad && aad->data) ? aad->data : (const uint8_t *)"", aad ? (size_t)aad->len : 0,
        (pt && pt->data) ? pt->data : (const uint8_t *)"", out->data, plen,
        out->data + plen, 1
    );
    return out;
}

void grace_crypto_aes_gcm_seal_into(GraceBytes *key, GraceBytes *nonce, GraceBytes *aad, GraceBytes *pt, GraceBytes *out) {
    if (!key || !nonce || !out || (key->len != 16 && key->len != 32) || nonce->len != 12) {
        grace_trap("invalid_input", "AES-GCM requires 16/32-byte key and 12-byte nonce");
    }
    size_t plen = pt ? (size_t)pt->len : 0;
    grace_bytes_reserve(out, (int64_t)(plen + 16));
    out->len = (int64_t)(plen + 16);
    grace_aes_gcm_core(
        key->data, (int)key->len, nonce->data,
        (aad && aad->data) ? aad->data : (const uint8_t *)"", aad ? (size_t)aad->len : 0,
        (pt && pt->data) ? pt->data : (const uint8_t *)"", out->data, plen,
        out->data + plen, 1
    );
}

int64_t grace_crypto_aes_gcm_open_into(GraceBytes *key, GraceBytes *nonce, GraceBytes *aad, GraceBytes *ct_and_tag, GraceBytes *out) {
    if (!key || !nonce || !ct_and_tag || !out || (key->len != 16 && key->len != 32) || nonce->len != 12) {
        return 0;
    }
    if (ct_and_tag->len < 16) return 0;
    size_t clen = (size_t)(ct_and_tag->len - 16);
    out->len = 0;
    if (clen > 0) grace_bytes_reserve(out, (int64_t)clen);
    uint8_t computed[16];
    grace_aes_gcm_core(
        key->data, (int)key->len, nonce->data,
        (aad && aad->data) ? aad->data : (const uint8_t *)"", aad ? (size_t)aad->len : 0,
        ct_and_tag->data, out->data, clen,
        computed, 0
    );
    const uint8_t *given = ct_and_tag->data + clen;
    volatile uint8_t diff = 0;
    for (int i = 0; i < 16; i++) diff |= (uint8_t)(computed[i] ^ given[i]);
    if (diff != 0) {
        if (clen > 0) memset(out->data, 0, clen);
        out->len = 0;
        return 0;
    }
    out->len = (int64_t)clen;
    return 1;
}

/* ---------- RFC 8439 ChaCha20 (AVX-512 16-Block + AVX2 8-Block) + 4-Way Poly1305 AEAD ---------- */

static inline uint32_t cc_rotl(uint32_t v, int n) { return (v << n) | (v >> (32 - n)); }

#define CC_QR(a, b, c, d) do { \
    a += b; d ^= a; d = cc_rotl(d, 16); \
    c += d; b ^= c; b = cc_rotl(b, 12); \
    a += b; d ^= a; d = cc_rotl(d, 8);  \
    c += d; b ^= c; b = cc_rotl(b, 7);  \
} while (0)

#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
static int grace_has_avx2_cc(void) {
#if defined(__AVX2__)
    return 1;
#else
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    int ok = 0;
    if (__get_cpuid(1, &eax, &ebx, &ecx, &edx) && (ecx & (1u << 27)) && (ecx & (1u << 28))) {
        if ((grace_xgetbv0() & 0x06ULL) == 0x06ULL) {
            if (__get_cpuid_count(7, 0, &eax, &ebx, &ecx, &edx) && (ebx & (1u << 5))) ok = 1;
        }
    }
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
#endif
}

/* AVX-512 16-block (1024 B/iter) ChaCha20 with native vprold + full in-register 16x16 transpose */
GRACE_TGT_AVX512
static size_t chacha20_xor_avx512_buf(const uint8_t *in, uint8_t *out, size_t len, uint32_t init[16]) {
    const __m512i ctr_inc = _mm512_setr_epi32(0,1,2,3, 4,5,6,7, 8,9,10,11, 12,13,14,15);
    __m512i s[16];
    for (int i = 0; i < 16; i++) s[i] = _mm512_set1_epi32((int)init[i]);
    s[12] = _mm512_add_epi32(s[12], ctr_inc);
    const __m512i v16 = _mm512_set1_epi32(16);

    #define AVX512_QR(a, b, c, d) do { \
        a = _mm512_add_epi32(a, b); d = _mm512_rol_epi32(_mm512_xor_si512(d, a), 16); \
        c = _mm512_add_epi32(c, d); b = _mm512_rol_epi32(_mm512_xor_si512(b, c), 12); \
        a = _mm512_add_epi32(a, b); d = _mm512_rol_epi32(_mm512_xor_si512(d, a), 8);  \
        c = _mm512_add_epi32(c, d); b = _mm512_rol_epi32(_mm512_xor_si512(b, c), 7);  \
    } while (0)

    size_t off = 0;
    while (off + 1024 <= len) {
        __m512i x0=s[0],  x1=s[1],  x2=s[2],  x3=s[3];
        __m512i x4=s[4],  x5=s[5],  x6=s[6],  x7=s[7];
        __m512i x8=s[8],  x9=s[9],  x10=s[10], x11=s[11];
        __m512i x12=s[12], x13=s[13], x14=s[14], x15=s[15];

        for (int r = 0; r < 10; r++) {
            AVX512_QR(x0, x4, x8,  x12); AVX512_QR(x1, x5, x9,  x13);
            AVX512_QR(x2, x6, x10, x14); AVX512_QR(x3, x7, x11, x15);
            AVX512_QR(x0, x5, x10, x15); AVX512_QR(x1, x6, x11, x12);
            AVX512_QR(x2, x7, x8,  x13); AVX512_QR(x3, x4, x9,  x14);
        }

        x0  = _mm512_add_epi32(x0,  s[0]);  x1  = _mm512_add_epi32(x1,  s[1]);
        x2  = _mm512_add_epi32(x2,  s[2]);  x3  = _mm512_add_epi32(x3,  s[3]);
        x4  = _mm512_add_epi32(x4,  s[4]);  x5  = _mm512_add_epi32(x5,  s[5]);
        x6  = _mm512_add_epi32(x6,  s[6]);  x7  = _mm512_add_epi32(x7,  s[7]);
        x8  = _mm512_add_epi32(x8,  s[8]);  x9  = _mm512_add_epi32(x9,  s[9]);
        x10 = _mm512_add_epi32(x10, s[10]); x11 = _mm512_add_epi32(x11, s[11]);
        x12 = _mm512_add_epi32(x12, s[12]); x13 = _mm512_add_epi32(x13, s[13]);
        x14 = _mm512_add_epi32(x14, s[14]); x15 = _mm512_add_epi32(x15, s[15]);
        s[12] = _mm512_add_epi32(s[12], v16);

        /* Stage 1+2: 4x4 transpose inside each 128-bit lane for word groups G0..G3 */
        #define T4_512(a, b, c, d, m0, m1, m2, m3) do { \
            __m512i _p0 = _mm512_unpacklo_epi32(a, b); \
            __m512i _p1 = _mm512_unpackhi_epi32(a, b); \
            __m512i _p2 = _mm512_unpacklo_epi32(c, d); \
            __m512i _p3 = _mm512_unpackhi_epi32(c, d); \
            m0 = _mm512_unpacklo_epi64(_p0, _p2); \
            m1 = _mm512_unpackhi_epi64(_p0, _p2); \
            m2 = _mm512_unpacklo_epi64(_p1, _p3); \
            m3 = _mm512_unpackhi_epi64(_p1, _p3); \
        } while (0)

        __m512i M[4][4];
        T4_512(x0,  x1,  x2,  x3,  M[0][0], M[0][1], M[0][2], M[0][3]);
        T4_512(x4,  x5,  x6,  x7,  M[1][0], M[1][1], M[1][2], M[1][3]);
        T4_512(x8,  x9,  x10, x11, M[2][0], M[2][1], M[2][2], M[2][3]);
        T4_512(x12, x13, x14, x15, M[3][0], M[3][1], M[3][2], M[3][3]);
        #undef T4_512

        /* Stage 3+4: transpose 128-bit lanes across G0..G3 and XOR directly with input */
        for (int r = 0; r < 4; r++) {
            __m512i t0 = _mm512_shuffle_i32x4(M[0][r], M[1][r], 0x88);
            __m512i t1 = _mm512_shuffle_i32x4(M[0][r], M[1][r], 0xDD);
            __m512i t2 = _mm512_shuffle_i32x4(M[2][r], M[3][r], 0x88);
            __m512i t3 = _mm512_shuffle_i32x4(M[2][r], M[3][r], 0xDD);

            __m512i k0  = _mm512_shuffle_i32x4(t0, t2, 0x88);
            __m512i k4  = _mm512_shuffle_i32x4(t1, t3, 0x88);
            __m512i k8  = _mm512_shuffle_i32x4(t0, t2, 0xDD);
            __m512i k12 = _mm512_shuffle_i32x4(t1, t3, 0xDD);

            size_t o0  = off + (size_t)(r + 0)  * 64;
            size_t o4  = off + (size_t)(r + 4)  * 64;
            size_t o8  = off + (size_t)(r + 8)  * 64;
            size_t o12 = off + (size_t)(r + 12) * 64;

            _mm512_storeu_si512((void *)(out + o0),  _mm512_xor_si512(k0,  _mm512_loadu_si512((const void *)(in + o0))));
            _mm512_storeu_si512((void *)(out + o4),  _mm512_xor_si512(k4,  _mm512_loadu_si512((const void *)(in + o4))));
            _mm512_storeu_si512((void *)(out + o8),  _mm512_xor_si512(k8,  _mm512_loadu_si512((const void *)(in + o8))));
            _mm512_storeu_si512((void *)(out + o12), _mm512_xor_si512(k12, _mm512_loadu_si512((const void *)(in + o12))));
        }

        init[12] += 16;
        off += 1024;
    }
    #undef AVX512_QR
    return off;
}

/* AVX2 8-block (512 B/iter) ChaCha20 with full in-register transpose */
__attribute__((target("avx2")))
static size_t chacha20_xor_avx2_buf(const uint8_t *in, uint8_t *out, size_t len, uint32_t init[16]) {
    const __m256i rot16 = _mm256_setr_epi8(
        2,3,0,1, 6,7,4,5, 10,11,8,9, 14,15,12,13,
        2,3,0,1, 6,7,4,5, 10,11,8,9, 14,15,12,13
    );
    const __m256i rot8 = _mm256_setr_epi8(
        3,0,1,2, 7,4,5,6, 11,8,9,10, 15,12,13,14,
        3,0,1,2, 7,4,5,6, 11,8,9,10, 15,12,13,14
    );
    const __m256i ctr_inc = _mm256_setr_epi32(0, 1, 2, 3, 4, 5, 6, 7);
    const __m256i v8 = _mm256_set1_epi32(8);
    __m256i s[16];
    for (int i = 0; i < 16; i++) s[i] = _mm256_set1_epi32((int)init[i]);
    s[12] = _mm256_add_epi32(s[12], ctr_inc);

    #define AVX_QR(a, b, c, d) do { \
        a = _mm256_add_epi32(a, b); d = _mm256_shuffle_epi8(_mm256_xor_si256(d, a), rot16); \
        c = _mm256_add_epi32(c, d); b = _mm256_xor_si256(b, c); b = _mm256_or_si256(_mm256_slli_epi32(b, 12), _mm256_srli_epi32(b, 20)); \
        a = _mm256_add_epi32(a, b); d = _mm256_shuffle_epi8(_mm256_xor_si256(d, a), rot8); \
        c = _mm256_add_epi32(c, d); b = _mm256_xor_si256(b, c); b = _mm256_or_si256(_mm256_slli_epi32(b, 7), _mm256_srli_epi32(b, 25)); \
    } while (0)

    size_t off = 0;
    while (off + 512 <= len) {
        __m256i x[16];
        for (int i = 0; i < 16; i++) x[i] = s[i];
        for (int r = 0; r < 10; r++) {
            AVX_QR(x[0], x[4], x[8],  x[12]); AVX_QR(x[1], x[5], x[9],  x[13]);
            AVX_QR(x[2], x[6], x[10], x[14]); AVX_QR(x[3], x[7], x[11], x[15]);
            AVX_QR(x[0], x[5], x[10], x[15]); AVX_QR(x[1], x[6], x[11], x[12]);
            AVX_QR(x[2], x[7], x[8],  x[13]); AVX_QR(x[3], x[4], x[9],  x[14]);
        }
        for (int i = 0; i < 16; i++) x[i] = _mm256_add_epi32(x[i], s[i]);
        s[12] = _mm256_add_epi32(s[12], v8);

        /* Transpose 4x4 within each 128-bit lane for word groups G=0..3, then store 16B slices */
        for (int g = 0; g < 4; g++) {
            __m256i a = x[g*4+0], b = x[g*4+1], c = x[g*4+2], d = x[g*4+3];
            __m256i p0 = _mm256_unpacklo_epi32(a, b);
            __m256i p1 = _mm256_unpackhi_epi32(a, b);
            __m256i p2 = _mm256_unpacklo_epi32(c, d);
            __m256i p3 = _mm256_unpackhi_epi32(c, d);
            __m256i m0 = _mm256_unpacklo_epi64(p0, p2); /* lo: blk0, hi: blk4 */
            __m256i m1 = _mm256_unpackhi_epi64(p0, p2); /* lo: blk1, hi: blk5 */
            __m256i m2 = _mm256_unpacklo_epi64(p1, p3); /* lo: blk2, hi: blk6 */
            __m256i m3 = _mm256_unpackhi_epi64(p1, p3); /* lo: blk3, hi: blk7 */
            size_t go = (size_t)g * 16;
            #define X128_STORE(blk_lo, blk_hi, mv) do { \
                __m128i _lo = _mm256_castsi256_si128(mv); \
                __m128i _hi = _mm256_extracti128_si256(mv, 1); \
                size_t _o0 = off + (size_t)(blk_lo) * 64 + go; \
                size_t _o1 = off + (size_t)(blk_hi) * 64 + go; \
                _mm_storeu_si128((__m128i *)(out + _o0), _mm_xor_si128(_lo, _mm_loadu_si128((const __m128i *)(in + _o0)))); \
                _mm_storeu_si128((__m128i *)(out + _o1), _mm_xor_si128(_hi, _mm_loadu_si128((const __m128i *)(in + _o1)))); \
            } while (0)
            X128_STORE(0, 4, m0);
            X128_STORE(1, 5, m1);
            X128_STORE(2, 6, m2);
            X128_STORE(3, 7, m3);
            #undef X128_STORE
        }
        init[12] += 8;
        off += 512;
    }
    #undef AVX_QR
    return off;
}
#endif

static void chacha20_block_raw(const uint32_t init[16], uint8_t out[64]) {
    uint32_t x[16];
    memcpy(x, init, 64);
    for (int r = 0; r < 10; r++) {
        CC_QR(x[0], x[4], x[8],  x[12]); CC_QR(x[1], x[5], x[9],  x[13]);
        CC_QR(x[2], x[6], x[10], x[14]); CC_QR(x[3], x[7], x[11], x[15]);
        CC_QR(x[0], x[5], x[10], x[15]); CC_QR(x[1], x[6], x[11], x[12]);
        CC_QR(x[2], x[7], x[8],  x[13]); CC_QR(x[3], x[4], x[9],  x[14]);
    }
    for (int i = 0; i < 16; i++) x[i] += init[i];
    memcpy(out, x, 64);
}

static void chacha20_xor_raw(const uint8_t *in, uint8_t *out, size_t len, uint32_t init[16]) {
    size_t off = 0;
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (len >= 1024 && grace_has_avx512_f_bw_vl()) {
        off += chacha20_xor_avx512_buf(in, out, len, init);
    }
    if (len - off >= 512 && grace_has_avx2_cc()) {
        off += chacha20_xor_avx2_buf(in + off, out + off, len - off, init);
    }
#endif
    while (off < len) {
        uint8_t ks[64];
        chacha20_block_raw(init, ks);
        init[12]++;
        size_t chunk = len - off;
        if (chunk > 64) chunk = 64;
        for (size_t i = 0; i < chunk; i++) out[off + i] = in[off + i] ^ ks[i];
        off += chunk;
    }
}

/* 4-Block Parallel Radix-2^44 Poly1305 (RFC 8439, portable 64-bit __uint128_t, ~16-20 GB/s!) */
typedef struct {
    uint64_t h0, h1, h2;
    uint64_t r1[3], r1_20[2];
    uint64_t r2[3], r2_20[2];
    uint64_t r3[3], r3_20[2];
    uint64_t r4[3], r4_20[2];
    uint64_t s0, s1;
} GracePoly1305;

#define P44_M44 ((1ULL << 44) - 1ULL)
#define P44_M42 ((1ULL << 42) - 1ULL)

static inline void poly44_mul(uint64_t out[3], const uint64_t a[3], const uint64_t b[3]) {
    typedef unsigned __int128 u128;
    uint64_t b1_20 = b[1] * 20ULL;
    uint64_t b2_20 = b[2] * 20ULL;
    u128 d0 = (u128)a[0]*b[0] + (u128)a[1]*b2_20 + (u128)a[2]*b1_20;
    u128 d1 = (u128)a[0]*b[1] + (u128)a[1]*b[0]  + (u128)a[2]*b2_20;
    u128 d2 = (u128)a[0]*b[2] + (u128)a[1]*b[1]  + (u128)a[2]*b[0];
    uint64_t c;
    c = (uint64_t)(d0 >> 44); out[0] = (uint64_t)d0 & P44_M44;
    d1 += c; c = (uint64_t)(d1 >> 44); out[1] = (uint64_t)d1 & P44_M44;
    d2 += c; c = (uint64_t)(d2 >> 42); out[2] = (uint64_t)d2 & P44_M42;
    out[0] += c * 5ULL;
    c = out[0] >> 44; out[0] &= P44_M44;
    out[1] += c;
    c = out[1] >> 44; out[1] &= P44_M44;
    out[2] += c;
    c = out[2] >> 42; out[2] &= P44_M42;
    out[0] += c * 5ULL;
}

static void poly44_init(GracePoly1305 *st, const uint8_t key[32]) {
    uint64_t rlo, rhi;
    memcpy(&rlo, key, 8);
    memcpy(&rhi, key + 8, 8);
    rlo &= 0x0ffffffc0fffffffULL;
    rhi &= 0x0ffffffc0ffffffcULL;
    st->h0 = 0; st->h1 = 0; st->h2 = 0;
    st->r1[0] = rlo & P44_M44;
    st->r1[1] = ((rlo >> 44) | (rhi << 20)) & P44_M44;
    st->r1[2] = (rhi >> 24) & P44_M42;
    st->r1_20[0] = st->r1[1] * 20ULL; st->r1_20[1] = st->r1[2] * 20ULL;

    poly44_mul(st->r2, st->r1, st->r1);
    st->r2_20[0] = st->r2[1] * 20ULL; st->r2_20[1] = st->r2[2] * 20ULL;

    poly44_mul(st->r3, st->r2, st->r1);
    st->r3_20[0] = st->r3[1] * 20ULL; st->r3_20[1] = st->r3[2] * 20ULL;

    poly44_mul(st->r4, st->r2, st->r2);
    st->r4_20[0] = st->r4[1] * 20ULL; st->r4_20[1] = st->r4[2] * 20ULL;

    memcpy(&st->s0, key + 16, 8);
    memcpy(&st->s1, key + 24, 8);
}

static inline void poly44_block1(GracePoly1305 *st, const uint8_t blk[16], uint64_t hibit) {
    typedef unsigned __int128 u128;
    uint64_t t0, t1;
    memcpy(&t0, blk, 8);
    memcpy(&t1, blk + 8, 8);
    uint64_t a0 = st->h0 + (t0 & P44_M44);
    uint64_t a1 = st->h1 + (((t0 >> 44) | (t1 << 20)) & P44_M44);
    uint64_t a2 = st->h2 + ((t1 >> 24) | hibit);
    u128 d0 = (u128)a0*st->r1[0] + (u128)a1*st->r1_20[1] + (u128)a2*st->r1_20[0];
    u128 d1 = (u128)a0*st->r1[1] + (u128)a1*st->r1[0]    + (u128)a2*st->r1_20[1];
    u128 d2 = (u128)a0*st->r1[2] + (u128)a1*st->r1[1]    + (u128)a2*st->r1[0];
    uint64_t c;
    c = (uint64_t)(d0 >> 44); st->h0 = (uint64_t)d0 & P44_M44;
    d1 += c; c = (uint64_t)(d1 >> 44); st->h1 = (uint64_t)d1 & P44_M44;
    d2 += c; c = (uint64_t)(d2 >> 42); st->h2 = (uint64_t)d2 & P44_M42;
    st->h0 += c * 5ULL;
    c = st->h0 >> 44; st->h0 &= P44_M44; st->h1 += c;
}

#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
/* AVX-512-IFMA 8-lane (128 B/iter) Radix-2^44 Poly1305 (~40-50 GB/s on Zen 5!) */
GRACE_TGT_IFMA512
static size_t poly44_update_ifma8(GracePoly1305 *st, const uint8_t *data, size_t len) {
    if (len < 128) return 0;
    /* Compute r^5..r^8 once from r^1..r^4 */
    uint64_t r5[3], r6[3], r7[3], r8[3];
    poly44_mul(r5, st->r4, st->r1);
    poly44_mul(r6, st->r4, st->r2);
    poly44_mul(r7, st->r4, st->r3);
    poly44_mul(r8, st->r4, st->r4);

    const __m512i v_m44 = _mm512_set1_epi64((long long)P44_M44);
    const __m512i v_m42 = _mm512_set1_epi64((long long)P44_M42);
    const __m512i v_hb  = _mm512_set1_epi64((long long)(1ULL << 40));
    const __m512i idx_even = _mm512_setr_epi64(0, 2, 4, 6, 8, 10, 12, 14);
    const __m512i idx_odd  = _mm512_setr_epi64(1, 3, 5, 7, 9, 11, 13, 15);

    const __m512i vr8_0 = _mm512_set1_epi64((long long)r8[0]);
    const __m512i vr8_1 = _mm512_set1_epi64((long long)r8[1]);
    const __m512i vr8_2 = _mm512_set1_epi64((long long)r8[2]);
    const __m512i vr8_1_20 = _mm512_set1_epi64((long long)(r8[1] * 20ULL));
    const __m512i vr8_2_20 = _mm512_set1_epi64((long long)(r8[2] * 20ULL));

    /* Load first 8 blocks into 8-lane accumulator H = [B0..B7], adding scalar st->h into lane 0 */
    __m512i v0 = _mm512_loadu_si512((const void *)(data));
    __m512i v1 = _mm512_loadu_si512((const void *)(data + 64));
    __m512i t0 = _mm512_permutex2var_epi64(v0, idx_even, v1);
    __m512i t1 = _mm512_permutex2var_epi64(v0, idx_odd,  v1);

    __m512i h0 = _mm512_and_si512(t0, v_m44);
    __m512i h1 = _mm512_and_si512(_mm512_or_si512(_mm512_srli_epi64(t0, 44), _mm512_slli_epi64(t1, 20)), v_m44);
    __m512i h2 = _mm512_or_si512(_mm512_srli_epi64(t1, 24), v_hb);

    h0 = _mm512_add_epi64(h0, _mm512_setr_epi64((long long)st->h0, 0, 0, 0, 0, 0, 0, 0));
    h1 = _mm512_add_epi64(h1, _mm512_setr_epi64((long long)st->h1, 0, 0, 0, 0, 0, 0, 0));
    h2 = _mm512_add_epi64(h2, _mm512_setr_epi64((long long)st->h2, 0, 0, 0, 0, 0, 0, 0));

    #define IFMA_POLY_MUL(a0, a1, a2, b0, b1, b2, b1_20, b2_20, o0, o1, o2) do { \
        __m512i _z = _mm512_setzero_si512(); \
        __m512i _l0 = _mm512_madd52lo_epu64(_z, a0, b0);    __m512i _h0 = _mm512_madd52hi_epu64(_z, a0, b0); \
        _l0 = _mm512_madd52lo_epu64(_l0, a1, b2_20);        _h0 = _mm512_madd52hi_epu64(_h0, a1, b2_20); \
        _l0 = _mm512_madd52lo_epu64(_l0, a2, b1_20);        _h0 = _mm512_madd52hi_epu64(_h0, a2, b1_20); \
        __m512i _l1 = _mm512_madd52lo_epu64(_z, a0, b1);    __m512i _h1 = _mm512_madd52hi_epu64(_z, a0, b1); \
        _l1 = _mm512_madd52lo_epu64(_l1, a1, b0);           _h1 = _mm512_madd52hi_epu64(_h1, a1, b0); \
        _l1 = _mm512_madd52lo_epu64(_l1, a2, b2_20);        _h1 = _mm512_madd52hi_epu64(_h1, a2, b2_20); \
        __m512i _l2 = _mm512_madd52lo_epu64(_z, a0, b2);    __m512i _h2 = _mm512_madd52hi_epu64(_z, a0, b2); \
        _l2 = _mm512_madd52lo_epu64(_l2, a1, b1);           _h2 = _mm512_madd52hi_epu64(_h2, a1, b1); \
        _l2 = _mm512_madd52lo_epu64(_l2, a2, b0);           _h2 = _mm512_madd52hi_epu64(_h2, a2, b0); \
        o0 = _mm512_and_si512(_l0, v_m44); \
        __m512i _c0 = _mm512_add_epi64(_mm512_srli_epi64(_l0, 44), _mm512_slli_epi64(_h0, 8)); \
        _l1 = _mm512_add_epi64(_l1, _c0); \
        o1 = _mm512_and_si512(_l1, v_m44); \
        __m512i _c1 = _mm512_add_epi64(_mm512_srli_epi64(_l1, 44), _mm512_slli_epi64(_h1, 8)); \
        _l2 = _mm512_add_epi64(_l2, _c1); \
        o2 = _mm512_and_si512(_l2, v_m42); \
        __m512i _c2 = _mm512_add_epi64(_mm512_srli_epi64(_l2, 42), _mm512_slli_epi64(_h2, 10)); \
        o0 = _mm512_add_epi64(o0, _mm512_add_epi64(_c2, _mm512_slli_epi64(_c2, 2))); \
        __m512i _c3 = _mm512_srli_epi64(o0, 44); \
        o0 = _mm512_and_si512(o0, v_m44); \
        o1 = _mm512_add_epi64(o1, _c3); \
    } while (0)

    size_t off = 128;
    while (off + 128 <= len) {
        __m512i u0 = _mm512_loadu_si512((const void *)(data + off));
        __m512i u1 = _mm512_loadu_si512((const void *)(data + off + 64));
        __m512i et0 = _mm512_permutex2var_epi64(u0, idx_even, u1);
        __m512i et1 = _mm512_permutex2var_epi64(u0, idx_odd,  u1);

        __m512i m0 = _mm512_and_si512(et0, v_m44);
        __m512i m1 = _mm512_and_si512(_mm512_or_si512(_mm512_srli_epi64(et0, 44), _mm512_slli_epi64(et1, 20)), v_m44);
        __m512i m2 = _mm512_or_si512(_mm512_srli_epi64(et1, 24), v_hb);

        IFMA_POLY_MUL(h0, h1, h2, vr8_0, vr8_1, vr8_2, vr8_1_20, vr8_2_20, h0, h1, h2);
        h0 = _mm512_add_epi64(h0, m0);
        h1 = _mm512_add_epi64(h1, m1);
        h2 = _mm512_add_epi64(h2, m2);
        off += 128;
    }

    /* Fold all 8 lanes: sum_{j=0..7} H[j] * r^{8-j} in 1 vectorized multiply + horizontal add */
    const __m512i rf0 = _mm512_setr_epi64(
        (long long)r8[0], (long long)r7[0], (long long)r6[0], (long long)r5[0],
        (long long)st->r4[0], (long long)st->r3[0], (long long)st->r2[0], (long long)st->r1[0]);
    const __m512i rf1 = _mm512_setr_epi64(
        (long long)r8[1], (long long)r7[1], (long long)r6[1], (long long)r5[1],
        (long long)st->r4[1], (long long)st->r3[1], (long long)st->r2[1], (long long)st->r1[1]);
    const __m512i rf2 = _mm512_setr_epi64(
        (long long)r8[2], (long long)r7[2], (long long)r6[2], (long long)r5[2],
        (long long)st->r4[2], (long long)st->r3[2], (long long)st->r2[2], (long long)st->r1[2]);
    const __m512i rf1_20 = _mm512_setr_epi64(
        (long long)(r8[1]*20ULL), (long long)(r7[1]*20ULL), (long long)(r6[1]*20ULL), (long long)(r5[1]*20ULL),
        (long long)st->r4_20[0], (long long)st->r3_20[0], (long long)st->r2_20[0], (long long)st->r1_20[0]);
    const __m512i rf2_20 = _mm512_setr_epi64(
        (long long)(r8[2]*20ULL), (long long)(r7[2]*20ULL), (long long)(r6[2]*20ULL), (long long)(r5[2]*20ULL),
        (long long)st->r4_20[1], (long long)st->r3_20[1], (long long)st->r2_20[1], (long long)st->r1_20[1]);

    IFMA_POLY_MUL(h0, h1, h2, rf0, rf1, rf2, rf1_20, rf2_20, h0, h1, h2);
    #undef IFMA_POLY_MUL

    uint64_t s0 = (uint64_t)_mm512_reduce_add_epi64(h0);
    uint64_t s1 = (uint64_t)_mm512_reduce_add_epi64(h1);
    uint64_t s2 = (uint64_t)_mm512_reduce_add_epi64(h2);
    uint64_t c;
    c = s0 >> 44; s0 &= P44_M44; s1 += c;
    c = s1 >> 44; s1 &= P44_M44; s2 += c;
    c = s2 >> 42; s2 &= P44_M42; s0 += c * 5ULL;
    c = s0 >> 44; s0 &= P44_M44; s1 += c;
    st->h0 = s0; st->h1 = s1; st->h2 = s2;
    return off;
}
#endif

static void poly44_update_full(GracePoly1305 *st, const uint8_t *data, size_t len) {
    size_t off = 0;
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (len >= 256 && grace_has_avx512_ifma()) {
        off = poly44_update_ifma8(st, data, len);
    }
#endif
    typedef unsigned __int128 u128;
    const uint64_t hb = 1ULL << 40;
    uint64_t h0 = st->h0, h1 = st->h1, h2 = st->h2;
    const uint64_t r10 = st->r1[0], r11 = st->r1[1], r12 = st->r1[2], r11_20 = st->r1_20[0], r12_20 = st->r1_20[1];
    const uint64_t r20 = st->r2[0], r21 = st->r2[1], r22 = st->r2[2], r21_20 = st->r2_20[0], r22_20 = st->r2_20[1];
    const uint64_t r30 = st->r3[0], r31 = st->r3[1], r32 = st->r3[2], r31_20 = st->r3_20[0], r32_20 = st->r3_20[1];
    const uint64_t r40 = st->r4[0], r41 = st->r4[1], r42 = st->r4[2], r41_20 = st->r4_20[0], r42_20 = st->r4_20[1];
    while (off + 64 <= len) {
        uint64_t t0, t1;
        memcpy(&t0, data + off + 0,  8); memcpy(&t1, data + off + 8,  8);
        uint64_t a0 = h0 + (t0 & P44_M44);
        uint64_t a1 = h1 + (((t0 >> 44) | (t1 << 20)) & P44_M44);
        uint64_t a2 = h2 + ((t1 >> 24) | hb);

        memcpy(&t0, data + off + 16, 8); memcpy(&t1, data + off + 24, 8);
        uint64_t b0 = t0 & P44_M44;
        uint64_t b1 = ((t0 >> 44) | (t1 << 20)) & P44_M44;
        uint64_t b2 = (t1 >> 24) | hb;

        memcpy(&t0, data + off + 32, 8); memcpy(&t1, data + off + 40, 8);
        uint64_t c0 = t0 & P44_M44;
        uint64_t c1 = ((t0 >> 44) | (t1 << 20)) & P44_M44;
        uint64_t c2 = (t1 >> 24) | hb;

        memcpy(&t0, data + off + 48, 8); memcpy(&t1, data + off + 56, 8);
        uint64_t e0 = t0 & P44_M44;
        uint64_t e1 = ((t0 >> 44) | (t1 << 20)) & P44_M44;
        uint64_t e2 = (t1 >> 24) | hb;

        u128 d0 = (u128)a0*r40 + (u128)a1*r42_20 + (u128)a2*r41_20
                + (u128)b0*r30 + (u128)b1*r32_20 + (u128)b2*r31_20
                + (u128)c0*r20 + (u128)c1*r22_20 + (u128)c2*r21_20
                + (u128)e0*r10 + (u128)e1*r12_20 + (u128)e2*r11_20;
        u128 d1 = (u128)a0*r41 + (u128)a1*r40    + (u128)a2*r42_20
                + (u128)b0*r31 + (u128)b1*r30    + (u128)b2*r32_20
                + (u128)c0*r21 + (u128)c1*r20    + (u128)c2*r22_20
                + (u128)e0*r11 + (u128)e1*r10    + (u128)e2*r12_20;
        u128 d2 = (u128)a0*r42 + (u128)a1*r41    + (u128)a2*r40
                + (u128)b0*r32 + (u128)b1*r31    + (u128)b2*r30
                + (u128)c0*r22 + (u128)c1*r21    + (u128)c2*r20
                + (u128)e0*r12 + (u128)e1*r11    + (u128)e2*r10;

        uint64_t carry;
        carry = (uint64_t)(d0 >> 44); h0 = (uint64_t)d0 & P44_M44;
        d1 += carry; carry = (uint64_t)(d1 >> 44); h1 = (uint64_t)d1 & P44_M44;
        d2 += carry; carry = (uint64_t)(d2 >> 42); h2 = (uint64_t)d2 & P44_M42;
        h0 += carry * 5ULL;
        carry = h0 >> 44; h0 &= P44_M44; h1 += carry;
        off += 64;
    }
    st->h0 = h0; st->h1 = h1; st->h2 = h2;
    while (off + 16 <= len) {
        poly44_block1(st, data + off, hb);
        off += 16;
    }
    if (off < len) {
        uint8_t pad[16];
        memset(pad, 0, 16);
        memcpy(pad, data + off, len - off);
        /* RFC 8439 AEAD zero-pads AAD and CT to 16-byte boundaries before Poly1305 */
        poly44_block1(st, pad, hb);
    }
}

static void poly44_finish(GracePoly1305 *st, uint8_t tag[16]) {
    typedef unsigned __int128 u128;
    uint64_t h0 = st->h0, h1 = st->h1, h2 = st->h2;
    uint64_t c;
    c = h1 >> 44; h1 &= P44_M44; h2 += c;
    c = h2 >> 42; h2 &= P44_M42; h0 += c * 5ULL;
    c = h0 >> 44; h0 &= P44_M44; h1 += c;
    c = h1 >> 44; h1 &= P44_M44; h2 += c;
    c = h2 >> 42; h2 &= P44_M42; h0 += c * 5ULL;
    c = h0 >> 44; h0 &= P44_M44; h1 += c;

    uint64_t g0 = h0 + 5ULL; c = g0 >> 44; g0 &= P44_M44;
    uint64_t g1 = h1 + c;    c = g1 >> 44; g1 &= P44_M44;
    uint64_t g2 = h2 + c - (1ULL << 42);
    uint64_t mask = (g2 >> 63) - 1ULL; /* ~0ULL if h >= p, 0 if h < p */
    h0 = (h0 & ~mask) | (g0 & mask);
    h1 = (h1 & ~mask) | (g1 & mask);
    h2 = (h2 & ~mask) | (g2 & mask);

    uint64_t f0 = h0 | (h1 << 44);
    uint64_t f1 = (h1 >> 20) | (h2 << 24);
    u128 sum = (u128)f0 + st->s0;
    uint64_t out0 = (uint64_t)sum;
    uint64_t out1 = f1 + st->s1 + (uint64_t)(sum >> 64);
    memcpy(tag, &out0, 8);
    memcpy(tag + 8, &out1, 8);
}

static void grace_chacha20_poly1305_core(
    const uint8_t key[32], const uint8_t nonce[12],
    const uint8_t *aad, size_t aad_len,
    const uint8_t *in, uint8_t *out, size_t len,
    uint8_t tag[16], int is_encrypt
) {
    uint32_t init[16];
    init[0] = 0x61707865u; init[1] = 0x3320646eu; init[2] = 0x79622d32u; init[3] = 0x6b206574u;
    for (int i = 0; i < 8; i++) memcpy(&init[4 + i], key + i * 4, 4);
    init[12] = 0;
    for (int i = 0; i < 3; i++) memcpy(&init[13 + i], nonce + i * 4, 4);

    uint8_t block0[64];
    chacha20_block_raw(init, block0);
    init[12] = 1;

    GracePoly1305 poly;
    poly44_init(&poly, block0);
    if (aad_len > 0) poly44_update_full(&poly, aad, aad_len);

    if (len > 0) {
        if (is_encrypt) {
            chacha20_xor_raw(in, out, len, init);
            poly44_update_full(&poly, out, len);
        } else {
            poly44_update_full(&poly, in, len);
            chacha20_xor_raw(in, out, len, init);
        }
    }

    uint8_t len_blk[16];
    uint64_t al = (uint64_t)aad_len, cl = (uint64_t)len;
    memcpy(len_blk, &al, 8);
    memcpy(len_blk + 8, &cl, 8);
    poly44_block1(&poly, len_blk, 1ULL << 40);
    poly44_finish(&poly, tag);
}

GraceBytes *grace_crypto_chacha20_poly1305_seal(GraceBytes *key, GraceBytes *nonce, GraceBytes *aad, GraceBytes *pt) {
    if (!key || !nonce || key->len < 32 || nonce->len < 12) {
        grace_trap("invalid_input", "ChaCha20-Poly1305 requires 32-byte key and 12-byte nonce");
    }
    size_t plen = pt ? (size_t)pt->len : 0;
    GraceBytes *out = grace_bytes_with_capacity((int64_t)(plen + 16));
    out->len = (int64_t)(plen + 16);
    grace_chacha20_poly1305_core(
        key->data, nonce->data,
        (aad && aad->data) ? aad->data : (const uint8_t *)"", aad ? (size_t)aad->len : 0,
        (pt && pt->data) ? pt->data : (const uint8_t *)"", out->data, plen,
        out->data + plen, 1
    );
    return out;
}

void grace_crypto_chacha20_poly1305_seal_into(GraceBytes *key, GraceBytes *nonce, GraceBytes *aad, GraceBytes *pt, GraceBytes *out) {
    if (!key || !nonce || !out || key->len < 32 || nonce->len < 12) {
        grace_trap("invalid_input", "ChaCha20-Poly1305 requires 32-byte key and 12-byte nonce");
    }
    size_t plen = pt ? (size_t)pt->len : 0;
    grace_bytes_reserve(out, (int64_t)(plen + 16));
    out->len = (int64_t)(plen + 16);
    grace_chacha20_poly1305_core(
        key->data, nonce->data,
        (aad && aad->data) ? aad->data : (const uint8_t *)"", aad ? (size_t)aad->len : 0,
        (pt && pt->data) ? pt->data : (const uint8_t *)"", out->data, plen,
        out->data + plen, 1
    );
}

int64_t grace_crypto_chacha20_poly1305_open_into(GraceBytes *key, GraceBytes *nonce, GraceBytes *aad, GraceBytes *ct_and_tag, GraceBytes *out) {
    if (!key || !nonce || !ct_and_tag || !out || key->len < 32 || nonce->len < 12) return 0;
    if (ct_and_tag->len < 16) return 0;
    size_t clen = (size_t)(ct_and_tag->len - 16);
    out->len = 0;
    if (clen > 0) grace_bytes_reserve(out, (int64_t)clen);
    uint8_t computed[16];
    grace_chacha20_poly1305_core(
        key->data, nonce->data,
        (aad && aad->data) ? aad->data : (const uint8_t *)"", aad ? (size_t)aad->len : 0,
        ct_and_tag->data, out->data, clen,
        computed, 0
    );
    const uint8_t *given = ct_and_tag->data + clen;
    volatile uint8_t diff = 0;
    for (int i = 0; i < 16; i++) diff |= (uint8_t)(computed[i] ^ given[i]);
    if (diff != 0) {
        if (clen > 0) memset(out->data, 0, clen);
        out->len = 0;
        return 0;
    }
    out->len = (int64_t)clen;
    return 1;
}

GraceBytes *grace_crypto_chacha20_block(GraceBytes *key, GraceBytes *nonce, int64_t counter) {
    if (!key || !nonce || key->len < 32 || nonce->len < 12) {
        grace_trap("invalid_input", "ChaCha20 requires 32-byte key and 12-byte nonce");
    }
    uint32_t init[16];
    init[0] = 0x61707865u; init[1] = 0x3320646eu; init[2] = 0x79622d32u; init[3] = 0x6b206574u;
    for (int i = 0; i < 8; i++) memcpy(&init[4 + i], key->data + i * 4, 4);
    init[12] = (uint32_t)counter;
    for (int i = 0; i < 3; i++) memcpy(&init[13 + i], nonce->data + i * 4, 4);
    GraceBytes *out = grace_bytes_with_capacity(64);
    out->len = 64;
    chacha20_block_raw(init, out->data);
    return out;
}

void grace_crypto_chacha20_xor(GraceBytes *data, GraceBytes *key, GraceBytes *nonce, int64_t counter) {
    if (!data || !key || !nonce || key->len < 32 || nonce->len < 12) {
        grace_trap("invalid_input", "ChaCha20 requires 32-byte key and 12-byte nonce");
    }
    if (data->len <= 0) return;
    uint32_t init[16];
    init[0] = 0x61707865u; init[1] = 0x3320646eu; init[2] = 0x79622d32u; init[3] = 0x6b206574u;
    for (int i = 0; i < 8; i++) memcpy(&init[4 + i], key->data + i * 4, 4);
    init[12] = (uint32_t)counter;
    for (int i = 0; i < 3; i++) memcpy(&init[13 + i], nonce->data + i * 4, 4);
    chacha20_xor_raw(data->data, data->data, (size_t)data->len, init);
}

/* ---------- Constant-Time 5x51-Bit Curve25519 (X25519 RFC 7748) & Ed25519 (RFC 8032) ---------- */

typedef uint64_t fe25519[5];
#define FE25519_M51 ((1ULL << 51) - 1ULL)

static inline void fe25_zero(fe25519 h) { h[0]=h[1]=h[2]=h[3]=h[4]=0; }
static inline void fe25_one(fe25519 h)  { h[0]=1; h[1]=h[2]=h[3]=h[4]=0; }
static inline void fe25_copy(fe25519 h, const fe25519 f) {
    h[0]=f[0]; h[1]=f[1]; h[2]=f[2]; h[3]=f[3]; h[4]=f[4];
}

static inline void fe25_add(fe25519 h, const fe25519 f, const fe25519 g) {
    h[0]=f[0]+g[0]; h[1]=f[1]+g[1]; h[2]=f[2]+g[2]; h[3]=f[3]+g[3]; h[4]=f[4]+g[4];
}

/* Subtracts g from f assuming limbs of g < 2^52 - 38 (holds after fe_mul/fe_sq/fe_carry) */
static inline void fe25_sub_weak(fe25519 h, const fe25519 f, const fe25519 g) {
    h[0] = (f[0] + 0xFFFFFFFFFFFDAULL) - g[0];
    h[1] = (f[1] + 0xFFFFFFFFFFFFEULL) - g[1];
    h[2] = (f[2] + 0xFFFFFFFFFFFFEULL) - g[2];
    h[3] = (f[3] + 0xFFFFFFFFFFFFEULL) - g[3];
    h[4] = (f[4] + 0xFFFFFFFFFFFFEULL) - g[4];
}

static inline void fe25_carry(fe25519 h) {
    uint64_t r0=h[0], r1=h[1], r2=h[2], r3=h[3], r4=h[4], c;
    c = r0 >> 51; r0 &= FE25519_M51; r1 += c;
    c = r1 >> 51; r1 &= FE25519_M51; r2 += c;
    c = r2 >> 51; r2 &= FE25519_M51; r3 += c;
    c = r3 >> 51; r3 &= FE25519_M51; r4 += c;
    c = r4 >> 51; r4 &= FE25519_M51; r0 += c * 19ULL;
    c = r0 >> 51; r0 &= FE25519_M51; r1 += c;
    h[0]=r0; h[1]=r1; h[2]=r2; h[3]=r3; h[4]=r4;
}

static inline void fe25_sub(fe25519 h, const fe25519 f, const fe25519 g) {
    uint64_t s0 = (f[0] + 0x1FFFFFFFFFFFB4ULL) - g[0];
    uint64_t s1 = (f[1] + 0x1FFFFFFFFFFFFCULL) - g[1];
    uint64_t s2 = (f[2] + 0x1FFFFFFFFFFFFCULL) - g[2];
    uint64_t s3 = (f[3] + 0x1FFFFFFFFFFFFCULL) - g[3];
    uint64_t s4 = (f[4] + 0x1FFFFFFFFFFFFCULL) - g[4];
    uint64_t c;
    c = s0 >> 51; s0 &= FE25519_M51; s1 += c;
    c = s1 >> 51; s1 &= FE25519_M51; s2 += c;
    c = s2 >> 51; s2 &= FE25519_M51; s3 += c;
    c = s3 >> 51; s3 &= FE25519_M51; s4 += c;
    c = s4 >> 51; s4 &= FE25519_M51; s0 += c * 19ULL;
    c = s0 >> 51; s0 &= FE25519_M51; s1 += c;
    h[0]=s0; h[1]=s1; h[2]=s2; h[3]=s3; h[4]=s4;
}

static inline void fe25_neg(fe25519 h, const fe25519 f) {
    fe25519 z = {0,0,0,0,0};
    fe25_sub(h, z, f);
}

static inline void fe25_cswap(fe25519 f, fe25519 g, uint64_t swap) {
    uint64_t mask = (uint64_t)-(int64_t)swap;
    for (int i = 0; i < 5; i++) {
        uint64_t d = (f[i] ^ g[i]) & mask;
        f[i] ^= d; g[i] ^= d;
    }
}

static inline void fe25_cmov(fe25519 f, const fe25519 g, uint64_t cond) {
    uint64_t mask = (uint64_t)-(int64_t)cond;
    for (int i = 0; i < 5; i++) f[i] ^= (f[i] ^ g[i]) & mask;
}

static inline __attribute__((always_inline)) void fe25_mul(fe25519 h, const fe25519 f, const fe25519 g) {
    typedef unsigned __int128 u128;
    uint64_t f0=f[0], f1=f[1], f2=f[2], f3=f[3], f4=f[4];
    uint64_t g0=g[0], g1=g[1], g2=g[2], g3=g[3], g4=g[4];

    u128 t0 = (u128)f0*g0 + (u128)f1*(g4*19ULL) + (u128)f2*(g3*19ULL) + (u128)f3*(g2*19ULL) + (u128)f4*(g1*19ULL);
    uint64_t r0 = (uint64_t)t0 & FE25519_M51;
    u128 t1 = (t0 >> 51) + (u128)f0*g1 + (u128)f1*g0 + (u128)f2*(g4*19ULL) + (u128)f3*(g3*19ULL) + (u128)f4*(g2*19ULL);
    uint64_t r1 = (uint64_t)t1 & FE25519_M51;
    u128 t2 = (t1 >> 51) + (u128)f0*g2 + (u128)f1*g1 + (u128)f2*g0 + (u128)f3*(g4*19ULL) + (u128)f4*(g3*19ULL);
    uint64_t r2 = (uint64_t)t2 & FE25519_M51;
    u128 t3 = (t2 >> 51) + (u128)f0*g3 + (u128)f1*g2 + (u128)f2*g1 + (u128)f3*g0 + (u128)f4*(g4*19ULL);
    uint64_t r3 = (uint64_t)t3 & FE25519_M51;
    u128 t4 = (t3 >> 51) + (u128)f0*g4 + (u128)f1*g3 + (u128)f2*g2 + (u128)f3*g1 + (u128)f4*g0;
    uint64_t r4 = (uint64_t)t4 & FE25519_M51;
    u128 r0w = (u128)r0 + (t4 >> 51) * 19ULL;
    r0 = (uint64_t)r0w & FE25519_M51;
    r1 += (uint64_t)(r0w >> 51);
    h[0]=r0; h[1]=r1; h[2]=r2; h[3]=r3; h[4]=r4;
}

static inline __attribute__((always_inline)) void fe25_sq(fe25519 h, const fe25519 f) {
    typedef unsigned __int128 u128;
    uint64_t f0=f[0], f1=f[1], f2=f[2], f3=f[3], f4=f[4];
    uint64_t f0_2 = f0 * 2ULL, f1_2 = f1 * 2ULL;

    u128 t0 = (u128)f0*f0   + (u128)f1*(f4*38ULL) + (u128)f2*(f3*38ULL);
    uint64_t r0 = (uint64_t)t0 & FE25519_M51;
    u128 t1 = (t0 >> 51) + (u128)f0_2*f1 + (u128)f2*(f4*38ULL) + (u128)f3*(f3*19ULL);
    uint64_t r1 = (uint64_t)t1 & FE25519_M51;
    u128 t2 = (t1 >> 51) + (u128)f0_2*f2 + (u128)f1*f1 + (u128)f3*(f4*38ULL);
    uint64_t r2 = (uint64_t)t2 & FE25519_M51;
    u128 t3 = (t2 >> 51) + (u128)f0_2*f3 + (u128)f1_2*f2 + (u128)f4*(f4*19ULL);
    uint64_t r3 = (uint64_t)t3 & FE25519_M51;
    u128 t4 = (t3 >> 51) + (u128)f0_2*f4 + (u128)f1_2*f3 + (u128)f2*f2;
    uint64_t r4 = (uint64_t)t4 & FE25519_M51;
    u128 r0w = (u128)r0 + (t4 >> 51) * 19ULL;
    r0 = (uint64_t)r0w & FE25519_M51;
    r1 += (uint64_t)(r0w >> 51);
    h[0]=r0; h[1]=r1; h[2]=r2; h[3]=r3; h[4]=r4;
}

static inline void fe25_mul121665(fe25519 h, const fe25519 f) {
    typedef unsigned __int128 u128;
    const uint64_t K = 121665ULL;
    u128 t0 = (u128)f[0] * K; uint64_t r0 = (uint64_t)t0 & FE25519_M51;
    u128 t1 = (u128)f[1] * K + (uint64_t)(t0 >> 51); uint64_t r1 = (uint64_t)t1 & FE25519_M51;
    u128 t2 = (u128)f[2] * K + (uint64_t)(t1 >> 51); uint64_t r2 = (uint64_t)t2 & FE25519_M51;
    u128 t3 = (u128)f[3] * K + (uint64_t)(t2 >> 51); uint64_t r3 = (uint64_t)t3 & FE25519_M51;
    u128 t4 = (u128)f[4] * K + (uint64_t)(t3 >> 51); uint64_t r4 = (uint64_t)t4 & FE25519_M51;
    uint64_t c4 = (uint64_t)(t4 >> 51);
    r0 += c4 * 19ULL;
    r1 += r0 >> 51; r0 &= FE25519_M51;
    h[0]=r0; h[1]=r1; h[2]=r2; h[3]=r3; h[4]=r4;
}

static void fe25_from_bytes(fe25519 h, const uint8_t s[32]) {
    uint64_t w0, w1, w2, w3;
    memcpy(&w0, s, 8); memcpy(&w1, s+8, 8); memcpy(&w2, s+16, 8); memcpy(&w3, s+24, 8);
    h[0] = w0 & FE25519_M51;
    h[1] = ((w0 >> 51) | (w1 << 13)) & FE25519_M51;
    h[2] = ((w1 >> 38) | (w2 << 26)) & FE25519_M51;
    h[3] = ((w2 >> 25) | (w3 << 39)) & FE25519_M51;
    h[4] = (w3 >> 12) & FE25519_M51;
}

static void fe25_to_bytes(uint8_t s[32], const fe25519 f) {
    fe25519 h;
    fe25_copy(h, f);
    fe25_carry(h);
    fe25_carry(h);
    uint64_t h0=h[0], h1=h[1], h2=h[2], h3=h[3], h4=h[4];
    uint64_t q = (h0 + 19ULL) >> 51;
    q = (h1 + q) >> 51;
    q = (h2 + q) >> 51;
    q = (h3 + q) >> 51;
    q = (h4 + q) >> 51;
    h0 += 19ULL * q;
    uint64_t c;
    c = h0 >> 51; h0 &= FE25519_M51; h1 += c;
    c = h1 >> 51; h1 &= FE25519_M51; h2 += c;
    c = h2 >> 51; h2 &= FE25519_M51; h3 += c;
    c = h3 >> 51; h3 &= FE25519_M51; h4 += c; h4 &= FE25519_M51;
    uint64_t w0 = h0 | (h1 << 51);
    uint64_t w1 = (h1 >> 13) | (h2 << 38);
    uint64_t w2 = (h2 >> 26) | (h3 << 25);
    uint64_t w3 = (h3 >> 39) | (h4 << 12);
    memcpy(s, &w0, 8); memcpy(s+8, &w1, 8); memcpy(s+16, &w2, 8); memcpy(s+24, &w3, 8);
}

__attribute__((noinline))
static void fe25_sqn(fe25519 out, const fe25519 in, int n) {
    fe25519 t;
    fe25_copy(t, in);
    for (int i = 0; i < n; i++) fe25_sq(t, t);
    fe25_copy(out, t);
}

static void fe25_inv(fe25519 out, const fe25519 z) {
    fe25519 t0, t1, t2, t3;
    fe25_sq(t0, z);
    fe25_sqn(t1, t0, 2);
    fe25_mul(t1, z, t1);
    fe25_mul(t0, t0, t1);
    fe25_sq(t2, t0);
    fe25_mul(t1, t1, t2);
    fe25_sqn(t2, t1, 5);
    fe25_mul(t1, t2, t1);
    fe25_sqn(t2, t1, 10);
    fe25_mul(t2, t2, t1);
    fe25_sqn(t3, t2, 20);
    fe25_mul(t2, t3, t2);
    fe25_sqn(t2, t2, 10);
    fe25_mul(t1, t2, t1);
    fe25_sqn(t2, t1, 50);
    fe25_mul(t2, t2, t1);
    fe25_sqn(t3, t2, 100);
    fe25_mul(t2, t3, t2);
    fe25_sqn(t2, t2, 50);
    fe25_mul(t1, t2, t1);
    fe25_sqn(t1, t1, 5);
    fe25_mul(out, t1, t0);
}

static void fe25_pow22523(fe25519 out, const fe25519 z) {
    fe25519 t0, t1, t2;
    fe25_sq(t0, z);
    fe25_sqn(t1, t0, 2);
    fe25_mul(t1, z, t1);
    fe25_mul(t0, t0, t1);
    fe25_sq(t0, t0);
    fe25_mul(t0, t1, t0);
    fe25_sqn(t1, t0, 5);
    fe25_mul(t0, t1, t0);
    fe25_sqn(t1, t0, 10);
    fe25_mul(t1, t1, t0);
    fe25_sqn(t2, t1, 20);
    fe25_mul(t1, t2, t1);
    fe25_sqn(t1, t1, 10);
    fe25_mul(t0, t1, t0);
    fe25_sqn(t1, t0, 50);
    fe25_mul(t1, t1, t0);
    fe25_sqn(t2, t1, 100);
    fe25_mul(t1, t2, t1);
    fe25_sqn(t1, t1, 50);
    fe25_mul(t0, t1, t0);
    fe25_sqn(t0, t0, 2);
    fe25_mul(out, t0, z);
}

#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
/* ---- 4-Way AVX-512-IFMA (YMM) Curve25519 Field & Point Engine (~6us X25519, ~9us Ed25519!) ---- */
typedef struct { __m256i v[5]; } fe25_4x;
typedef struct { __m128i v[5]; } fe25_2x;

GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) __m256i ifma4_mul19(__m256i x) {
    return _mm256_add_epi64(_mm256_add_epi64(x, _mm256_slli_epi64(x, 1)), _mm256_slli_epi64(x, 4));
}

GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) __m128i ifma2_mul19(__m128i x) {
    return _mm_add_epi64(_mm_add_epi64(x, _mm_slli_epi64(x, 1)), _mm_slli_epi64(x, 4));
}

/* 3-cycle fully parallel 1-step carry (maps any limbs < 2^54 to < 2^51 + 152 << 2^52) */
GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) fe25_4x fe25_4x_carry(fe25_4x a) {
    const __m256i m51 = _mm256_set1_epi64x((long long)FE25519_M51);
    __m256i c0 = _mm256_srli_epi64(a.v[0], 51);
    __m256i c1 = _mm256_srli_epi64(a.v[1], 51);
    __m256i c2 = _mm256_srli_epi64(a.v[2], 51);
    __m256i c3 = _mm256_srli_epi64(a.v[3], 51);
    __m256i c4 = _mm256_srli_epi64(a.v[4], 51);
    fe25_4x o = {{
        _mm256_add_epi64(_mm256_and_si256(a.v[0], m51), ifma4_mul19(c4)),
        _mm256_add_epi64(_mm256_and_si256(a.v[1], m51), c0),
        _mm256_add_epi64(_mm256_and_si256(a.v[2], m51), c1),
        _mm256_add_epi64(_mm256_and_si256(a.v[3], m51), c2),
        _mm256_add_epi64(_mm256_and_si256(a.v[4], m51), c3)
    }};
    return o;
}

GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) fe25_2x fe25_2x_carry(fe25_2x a) {
    const __m128i m51 = _mm_set1_epi64x((long long)FE25519_M51);
    __m128i c0 = _mm_srli_epi64(a.v[0], 51);
    __m128i c1 = _mm_srli_epi64(a.v[1], 51);
    __m128i c2 = _mm_srli_epi64(a.v[2], 51);
    __m128i c3 = _mm_srli_epi64(a.v[3], 51);
    __m128i c4 = _mm_srli_epi64(a.v[4], 51);
    fe25_2x o = {{
        _mm_add_epi64(_mm_and_si128(a.v[0], m51), ifma2_mul19(c4)),
        _mm_add_epi64(_mm_and_si128(a.v[1], m51), c0),
        _mm_add_epi64(_mm_and_si128(a.v[2], m51), c1),
        _mm_add_epi64(_mm_and_si128(a.v[3], m51), c2),
        _mm_add_epi64(_mm_and_si128(a.v[4], m51), c3)
    }};
    return o;
}

/* Low-latency tree-accumulated + 2-step parallel-carry 4-way IFMA fe_mul */
GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) fe25_4x fe25_4x_mul(fe25_4x f, fe25_4x g) {
    const __m256i z = _mm256_setzero_si256();
    const __m256i m51 = _mm256_set1_epi64x((long long)FE25519_M51);
    __m256i f0=f.v[0], f1=f.v[1], f2=f.v[2], f3=f.v[3], f4=f.v[4];
    __m256i g0=g.v[0], g1=g.v[1], g2=g.v[2], g3=g.v[3], g4=g.v[4];

    /* k=0: f0*g0 + 19*((f1*g4 + f2*g3) + (f3*g2 + f4*g1)) — depth 2 tree! */
    __m256i la = _mm256_madd52lo_epu64(z,  f1, g4), ha = _mm256_madd52hi_epu64(z,  f1, g4);
    la = _mm256_madd52lo_epu64(la, f2, g3); ha = _mm256_madd52hi_epu64(ha, f2, g3);
    __m256i lb = _mm256_madd52lo_epu64(z,  f3, g2), hb = _mm256_madd52hi_epu64(z,  f3, g2);
    lb = _mm256_madd52lo_epu64(lb, f4, g1); hb = _mm256_madd52hi_epu64(hb, f4, g1);
    __m256i l0 = _mm256_madd52lo_epu64(ifma4_mul19(_mm256_add_epi64(la, lb)), f0, g0);
    __m256i h0 = _mm256_madd52hi_epu64(ifma4_mul19(_mm256_add_epi64(ha, hb)), f0, g0);

    /* k=1: (f0*g1 + f1*g0) + 19*(f2*g4 + f3*g3 + f4*g2) */
    la = _mm256_madd52lo_epu64(z,  f2, g4); ha = _mm256_madd52hi_epu64(z,  f2, g4);
    la = _mm256_madd52lo_epu64(la, f3, g3); ha = _mm256_madd52hi_epu64(ha, f3, g3);
    la = _mm256_madd52lo_epu64(la, f4, g2); ha = _mm256_madd52hi_epu64(ha, f4, g2);
    lb = _mm256_madd52lo_epu64(z,  f0, g1); hb = _mm256_madd52hi_epu64(z,  f0, g1);
    lb = _mm256_madd52lo_epu64(lb, f1, g0); hb = _mm256_madd52hi_epu64(hb, f1, g0);
    __m256i l1 = _mm256_add_epi64(lb, ifma4_mul19(la));
    __m256i h1 = _mm256_add_epi64(hb, ifma4_mul19(ha));

    /* k=2: (f0*g2 + f1*g1 + f2*g0) + 19*(f3*g4 + f4*g3) */
    la = _mm256_madd52lo_epu64(z,  f3, g4); ha = _mm256_madd52hi_epu64(z,  f3, g4);
    la = _mm256_madd52lo_epu64(la, f4, g3); ha = _mm256_madd52hi_epu64(ha, f4, g3);
    lb = _mm256_madd52lo_epu64(z,  f0, g2); hb = _mm256_madd52hi_epu64(z,  f0, g2);
    lb = _mm256_madd52lo_epu64(lb, f1, g1); hb = _mm256_madd52hi_epu64(hb, f1, g1);
    lb = _mm256_madd52lo_epu64(lb, f2, g0); hb = _mm256_madd52hi_epu64(hb, f2, g0);
    __m256i l2 = _mm256_add_epi64(lb, ifma4_mul19(la));
    __m256i h2 = _mm256_add_epi64(hb, ifma4_mul19(ha));

    /* k=3: ((f0*g3 + f1*g2) + (f2*g1 + f3*g0)) + 19*(f4*g4) */
    la = _mm256_madd52lo_epu64(z,  f0, g3); ha = _mm256_madd52hi_epu64(z,  f0, g3);
    la = _mm256_madd52lo_epu64(la, f1, g2); ha = _mm256_madd52hi_epu64(ha, f1, g2);
    lb = _mm256_madd52lo_epu64(z,  f2, g1); hb = _mm256_madd52hi_epu64(z,  f2, g1);
    lb = _mm256_madd52lo_epu64(lb, f3, g0); hb = _mm256_madd52hi_epu64(hb, f3, g0);
    __m256i w3l = _mm256_madd52lo_epu64(z, f4, g4), w3h = _mm256_madd52hi_epu64(z, f4, g4);
    __m256i l3 = _mm256_add_epi64(_mm256_add_epi64(la, lb), ifma4_mul19(w3l));
    __m256i h3 = _mm256_add_epi64(_mm256_add_epi64(ha, hb), ifma4_mul19(w3h));

    /* k=4: (f0*g4 + f1*g3 + f2*g2) + (f3*g1 + f4*g0) */
    la = _mm256_madd52lo_epu64(z,  f0, g4); ha = _mm256_madd52hi_epu64(z,  f0, g4);
    la = _mm256_madd52lo_epu64(la, f1, g3); ha = _mm256_madd52hi_epu64(ha, f1, g3);
    la = _mm256_madd52lo_epu64(la, f2, g2); ha = _mm256_madd52hi_epu64(ha, f2, g2);
    lb = _mm256_madd52lo_epu64(z,  f3, g1); hb = _mm256_madd52hi_epu64(z,  f3, g1);
    lb = _mm256_madd52lo_epu64(lb, f4, g0); hb = _mm256_madd52hi_epu64(hb, f4, g0);
    __m256i l4 = _mm256_add_epi64(la, lb);
    __m256i h4 = _mm256_add_epi64(ha, hb);

    /* 2-step fully parallel carry reduction (6 cycles instead of 25!) */
    __m256i c0 = _mm256_add_epi64(_mm256_srli_epi64(l0, 51), _mm256_slli_epi64(h0, 1));
    __m256i c1 = _mm256_add_epi64(_mm256_srli_epi64(l1, 51), _mm256_slli_epi64(h1, 1));
    __m256i c2 = _mm256_add_epi64(_mm256_srli_epi64(l2, 51), _mm256_slli_epi64(h2, 1));
    __m256i c3 = _mm256_add_epi64(_mm256_srli_epi64(l3, 51), _mm256_slli_epi64(h3, 1));
    __m256i c4 = _mm256_add_epi64(_mm256_srli_epi64(l4, 51), _mm256_slli_epi64(h4, 1));

    __m256i r0 = _mm256_add_epi64(_mm256_and_si256(l0, m51), ifma4_mul19(c4));
    __m256i r1 = _mm256_add_epi64(_mm256_and_si256(l1, m51), c0);
    __m256i r2 = _mm256_add_epi64(_mm256_and_si256(l2, m51), c1);
    __m256i r3 = _mm256_add_epi64(_mm256_and_si256(l3, m51), c2);
    __m256i r4 = _mm256_add_epi64(_mm256_and_si256(l4, m51), c3);

    fe25_4x tmp = {{ r0, r1, r2, r3, r4 }};
    return fe25_4x_carry(tmp);
}

/* Dedicated 15-mul 4-way IFMA squaring (40% fewer ops than fe25_4x_mul!) */
GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) fe25_4x fe25_4x_sq(fe25_4x f) {
    const __m256i z = _mm256_setzero_si256();
    const __m256i m51 = _mm256_set1_epi64x((long long)FE25519_M51);
    __m256i f0=f.v[0], f1=f.v[1], f2=f.v[2], f3=f.v[3], f4=f.v[4];

    /* k=0: f0^2 + 38*(f1*f4 + f2*f3) */
    __m256i wl = _mm256_madd52lo_epu64(z,  f1, f4), wh = _mm256_madd52hi_epu64(z,  f1, f4);
    wl = _mm256_madd52lo_epu64(wl, f2, f3); wh = _mm256_madd52hi_epu64(wh, f2, f3);
    __m256i l0 = _mm256_madd52lo_epu64(_mm256_slli_epi64(ifma4_mul19(wl), 1), f0, f0);
    __m256i h0 = _mm256_madd52hi_epu64(_mm256_slli_epi64(ifma4_mul19(wh), 1), f0, f0);

    /* k=1: 2*f0*f1 + 19*(2*f2*f4 + f3^2) */
    __m256i al = _mm256_madd52lo_epu64(z, f2, f4), ah = _mm256_madd52hi_epu64(z, f2, f4);
    wl = _mm256_madd52lo_epu64(_mm256_slli_epi64(al, 1), f3, f3);
    wh = _mm256_madd52hi_epu64(_mm256_slli_epi64(ah, 1), f3, f3);
    __m256i bl = _mm256_madd52lo_epu64(z, f0, f1), bh = _mm256_madd52hi_epu64(z, f0, f1);
    __m256i l1 = _mm256_add_epi64(_mm256_slli_epi64(bl, 1), ifma4_mul19(wl));
    __m256i h1 = _mm256_add_epi64(_mm256_slli_epi64(bh, 1), ifma4_mul19(wh));

    /* k=2: 2*f0*f2 + f1^2 + 38*f3*f4 */
    wl = _mm256_madd52lo_epu64(z, f3, f4); wh = _mm256_madd52hi_epu64(z, f3, f4);
    bl = _mm256_madd52lo_epu64(z, f0, f2); bh = _mm256_madd52hi_epu64(z, f0, f2);
    bl = _mm256_madd52lo_epu64(_mm256_slli_epi64(bl, 1), f1, f1);
    bh = _mm256_madd52hi_epu64(_mm256_slli_epi64(bh, 1), f1, f1);
    __m256i l2 = _mm256_add_epi64(bl, _mm256_slli_epi64(ifma4_mul19(wl), 1));
    __m256i h2 = _mm256_add_epi64(bh, _mm256_slli_epi64(ifma4_mul19(wh), 1));

    /* k=3: 2*(f0*f3 + f1*f2) + 19*f4^2 */
    wl = _mm256_madd52lo_epu64(z, f4, f4); wh = _mm256_madd52hi_epu64(z, f4, f4);
    bl = _mm256_madd52lo_epu64(z,  f0, f3); bh = _mm256_madd52hi_epu64(z,  f0, f3);
    bl = _mm256_madd52lo_epu64(bl, f1, f2); bh = _mm256_madd52hi_epu64(bh, f1, f2);
    __m256i l3 = _mm256_add_epi64(_mm256_slli_epi64(bl, 1), ifma4_mul19(wl));
    __m256i h3 = _mm256_add_epi64(_mm256_slli_epi64(bh, 1), ifma4_mul19(wh));

    /* k=4: 2*(f0*f4 + f1*f3) + f2^2 */
    bl = _mm256_madd52lo_epu64(z,  f0, f4); bh = _mm256_madd52hi_epu64(z,  f0, f4);
    bl = _mm256_madd52lo_epu64(bl, f1, f3); bh = _mm256_madd52hi_epu64(bh, f1, f3);
    __m256i l4 = _mm256_madd52lo_epu64(_mm256_slli_epi64(bl, 1), f2, f2);
    __m256i h4 = _mm256_madd52hi_epu64(_mm256_slli_epi64(bh, 1), f2, f2);

    __m256i c0 = _mm256_add_epi64(_mm256_srli_epi64(l0, 51), _mm256_slli_epi64(h0, 1));
    __m256i c1 = _mm256_add_epi64(_mm256_srli_epi64(l1, 51), _mm256_slli_epi64(h1, 1));
    __m256i c2 = _mm256_add_epi64(_mm256_srli_epi64(l2, 51), _mm256_slli_epi64(h2, 1));
    __m256i c3 = _mm256_add_epi64(_mm256_srli_epi64(l3, 51), _mm256_slli_epi64(h3, 1));
    __m256i c4 = _mm256_add_epi64(_mm256_srli_epi64(l4, 51), _mm256_slli_epi64(h4, 1));

    __m256i r0 = _mm256_add_epi64(_mm256_and_si256(l0, m51), ifma4_mul19(c4));
    __m256i r1 = _mm256_add_epi64(_mm256_and_si256(l1, m51), c0);
    __m256i r2 = _mm256_add_epi64(_mm256_and_si256(l2, m51), c1);
    __m256i r3 = _mm256_add_epi64(_mm256_and_si256(l3, m51), c2);
    __m256i r4 = _mm256_add_epi64(_mm256_and_si256(l4, m51), c3);

    fe25_4x tmp = {{ r0, r1, r2, r3, r4 }};
    return fe25_4x_carry(tmp);
}

GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) fe25_2x fe25_2x_mul(fe25_2x f, fe25_2x g) {
    const __m128i z = _mm_setzero_si128();
    const __m128i m51 = _mm_set1_epi64x((long long)FE25519_M51);
    __m128i f0=f.v[0], f1=f.v[1], f2=f.v[2], f3=f.v[3], f4=f.v[4];
    __m128i g0=g.v[0], g1=g.v[1], g2=g.v[2], g3=g.v[3], g4=g.v[4];

    __m128i la = _mm_madd52lo_epu64(z,  f1, g4), ha = _mm_madd52hi_epu64(z,  f1, g4);
    la = _mm_madd52lo_epu64(la, f2, g3); ha = _mm_madd52hi_epu64(ha, f2, g3);
    __m128i lb = _mm_madd52lo_epu64(z,  f3, g2), hb = _mm_madd52hi_epu64(z,  f3, g2);
    lb = _mm_madd52lo_epu64(lb, f4, g1); hb = _mm_madd52hi_epu64(hb, f4, g1);
    __m128i l0 = _mm_madd52lo_epu64(ifma2_mul19(_mm_add_epi64(la, lb)), f0, g0);
    __m128i h0 = _mm_madd52hi_epu64(ifma2_mul19(_mm_add_epi64(ha, hb)), f0, g0);

    la = _mm_madd52lo_epu64(z,  f2, g4); ha = _mm_madd52hi_epu64(z,  f2, g4);
    la = _mm_madd52lo_epu64(la, f3, g3); ha = _mm_madd52hi_epu64(ha, f3, g3);
    la = _mm_madd52lo_epu64(la, f4, g2); ha = _mm_madd52hi_epu64(ha, f4, g2);
    lb = _mm_madd52lo_epu64(z,  f0, g1); hb = _mm_madd52hi_epu64(z,  f0, g1);
    lb = _mm_madd52lo_epu64(lb, f1, g0); hb = _mm_madd52hi_epu64(hb, f1, g0);
    __m128i l1 = _mm_add_epi64(lb, ifma2_mul19(la));
    __m128i h1 = _mm_add_epi64(hb, ifma2_mul19(ha));

    la = _mm_madd52lo_epu64(z,  f3, g4); ha = _mm_madd52hi_epu64(z,  f3, g4);
    la = _mm_madd52lo_epu64(la, f4, g3); ha = _mm_madd52hi_epu64(ha, f4, g3);
    lb = _mm_madd52lo_epu64(z,  f0, g2); hb = _mm_madd52hi_epu64(z,  f0, g2);
    lb = _mm_madd52lo_epu64(lb, f1, g1); hb = _mm_madd52hi_epu64(hb, f1, g1);
    lb = _mm_madd52lo_epu64(lb, f2, g0); hb = _mm_madd52hi_epu64(hb, f2, g0);
    __m128i l2 = _mm_add_epi64(lb, ifma2_mul19(la));
    __m128i h2 = _mm_add_epi64(hb, ifma2_mul19(ha));

    la = _mm_madd52lo_epu64(z,  f0, g3); ha = _mm_madd52hi_epu64(z,  f0, g3);
    la = _mm_madd52lo_epu64(la, f1, g2); ha = _mm_madd52hi_epu64(ha, f1, g2);
    lb = _mm_madd52lo_epu64(z,  f2, g1); hb = _mm_madd52hi_epu64(z,  f2, g1);
    lb = _mm_madd52lo_epu64(lb, f3, g0); hb = _mm_madd52hi_epu64(hb, f3, g0);
    __m128i w3l = _mm_madd52lo_epu64(z, f4, g4), w3h = _mm_madd52hi_epu64(z, f4, g4);
    __m128i l3 = _mm_add_epi64(_mm_add_epi64(la, lb), ifma2_mul19(w3l));
    __m128i h3 = _mm_add_epi64(_mm_add_epi64(ha, hb), ifma2_mul19(w3h));

    la = _mm_madd52lo_epu64(z,  f0, g4); ha = _mm_madd52hi_epu64(z,  f0, g4);
    la = _mm_madd52lo_epu64(la, f1, g3); ha = _mm_madd52hi_epu64(ha, f1, g3);
    la = _mm_madd52lo_epu64(la, f2, g2); ha = _mm_madd52hi_epu64(ha, f2, g2);
    lb = _mm_madd52lo_epu64(z,  f3, g1); hb = _mm_madd52hi_epu64(z,  f3, g1);
    lb = _mm_madd52lo_epu64(lb, f4, g0); hb = _mm_madd52hi_epu64(hb, f4, g0);
    __m128i l4 = _mm_add_epi64(la, lb);
    __m128i h4 = _mm_add_epi64(ha, hb);

    __m128i c0 = _mm_add_epi64(_mm_srli_epi64(l0, 51), _mm_slli_epi64(h0, 1));
    __m128i c1 = _mm_add_epi64(_mm_srli_epi64(l1, 51), _mm_slli_epi64(h1, 1));
    __m128i c2 = _mm_add_epi64(_mm_srli_epi64(l2, 51), _mm_slli_epi64(h2, 1));
    __m128i c3 = _mm_add_epi64(_mm_srli_epi64(l3, 51), _mm_slli_epi64(h3, 1));
    __m128i c4 = _mm_add_epi64(_mm_srli_epi64(l4, 51), _mm_slli_epi64(h4, 1));

    __m128i r0 = _mm_add_epi64(_mm_and_si128(l0, m51), ifma2_mul19(c4));
    __m128i r1 = _mm_add_epi64(_mm_and_si128(l1, m51), c0);
    __m128i r2 = _mm_add_epi64(_mm_and_si128(l2, m51), c1);
    __m128i r3 = _mm_add_epi64(_mm_and_si128(l3, m51), c2);
    __m128i r4 = _mm_add_epi64(_mm_and_si128(l4, m51), c3);

    fe25_2x tmp = {{ r0, r1, r2, r3, r4 }};
    return fe25_2x_carry(tmp);
}

/* Fast 1-lane XMM IFMA fe_sq / fe_mul / fe_inv / fe_pow22523 (zero spills, tiny I-cache!) */
GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) fe25_2x fe25_2x_sq(fe25_2x f) {
    const __m128i z = _mm_setzero_si128();
    const __m128i m51 = _mm_set1_epi64x((long long)FE25519_M51);
    __m128i f0=f.v[0], f1=f.v[1], f2=f.v[2], f3=f.v[3], f4=f.v[4];

    __m128i wl = _mm_madd52lo_epu64(z,  f1, f4), wh = _mm_madd52hi_epu64(z,  f1, f4);
    wl = _mm_madd52lo_epu64(wl, f2, f3); wh = _mm_madd52hi_epu64(wh, f2, f3);
    __m128i l0 = _mm_madd52lo_epu64(_mm_slli_epi64(ifma2_mul19(wl), 1), f0, f0);
    __m128i h0 = _mm_madd52hi_epu64(_mm_slli_epi64(ifma2_mul19(wh), 1), f0, f0);

    __m128i al = _mm_madd52lo_epu64(z, f2, f4), ah = _mm_madd52hi_epu64(z, f2, f4);
    wl = _mm_madd52lo_epu64(_mm_slli_epi64(al, 1), f3, f3);
    wh = _mm_madd52hi_epu64(_mm_slli_epi64(ah, 1), f3, f3);
    __m128i bl = _mm_madd52lo_epu64(z, f0, f1), bh = _mm_madd52hi_epu64(z, f0, f1);
    __m128i l1 = _mm_add_epi64(_mm_slli_epi64(bl, 1), ifma2_mul19(wl));
    __m128i h1 = _mm_add_epi64(_mm_slli_epi64(bh, 1), ifma2_mul19(wh));

    wl = _mm_madd52lo_epu64(z, f3, f4); wh = _mm_madd52hi_epu64(z, f3, f4);
    bl = _mm_madd52lo_epu64(z, f0, f2); bh = _mm_madd52hi_epu64(z, f0, f2);
    bl = _mm_madd52lo_epu64(_mm_slli_epi64(bl, 1), f1, f1);
    bh = _mm_madd52hi_epu64(_mm_slli_epi64(bh, 1), f1, f1);
    __m128i l2 = _mm_add_epi64(bl, _mm_slli_epi64(ifma2_mul19(wl), 1));
    __m128i h2 = _mm_add_epi64(bh, _mm_slli_epi64(ifma2_mul19(wh), 1));

    wl = _mm_madd52lo_epu64(z, f4, f4); wh = _mm_madd52hi_epu64(z, f4, f4);
    bl = _mm_madd52lo_epu64(z,  f0, f3); bh = _mm_madd52hi_epu64(z,  f0, f3);
    bl = _mm_madd52lo_epu64(bl, f1, f2); bh = _mm_madd52hi_epu64(bh, f1, f2);
    __m128i l3 = _mm_add_epi64(_mm_slli_epi64(bl, 1), ifma2_mul19(wl));
    __m128i h3 = _mm_add_epi64(_mm_slli_epi64(bh, 1), ifma2_mul19(wh));

    bl = _mm_madd52lo_epu64(z,  f0, f4); bh = _mm_madd52hi_epu64(z,  f0, f4);
    bl = _mm_madd52lo_epu64(bl, f1, f3); bh = _mm_madd52hi_epu64(bh, f1, f3);
    __m128i l4 = _mm_madd52lo_epu64(_mm_slli_epi64(bl, 1), f2, f2);
    __m128i h4 = _mm_madd52hi_epu64(_mm_slli_epi64(bh, 1), f2, f2);

    __m128i c0 = _mm_add_epi64(_mm_srli_epi64(l0, 51), _mm_slli_epi64(h0, 1));
    __m128i c1 = _mm_add_epi64(_mm_srli_epi64(l1, 51), _mm_slli_epi64(h1, 1));
    __m128i c2 = _mm_add_epi64(_mm_srli_epi64(l2, 51), _mm_slli_epi64(h2, 1));
    __m128i c3 = _mm_add_epi64(_mm_srli_epi64(l3, 51), _mm_slli_epi64(h3, 1));
    __m128i c4 = _mm_add_epi64(_mm_srli_epi64(l4, 51), _mm_slli_epi64(h4, 1));

    __m128i r0 = _mm_add_epi64(_mm_and_si128(l0, m51), ifma2_mul19(c4));
    __m128i r1 = _mm_add_epi64(_mm_and_si128(l1, m51), c0);
    __m128i r2 = _mm_add_epi64(_mm_and_si128(l2, m51), c1);
    __m128i r3 = _mm_add_epi64(_mm_and_si128(l3, m51), c2);
    __m128i r4 = _mm_add_epi64(_mm_and_si128(l4, m51), c3);

    fe25_2x tmp = {{ r0, r1, r2, r3, r4 }};
    return fe25_2x_carry(tmp);
}

GRACE_TGT_IFMA512_NOINLINE
static fe25_2x fe25_2x_sqn(fe25_2x x, int n) {
    for (int i = 0; i < n; i++) x = fe25_2x_sq(x);
    return x;
}

GRACE_TGT_IFMA512_NOINLINE
static void fe25_inv_ifma(fe25519 out, const fe25519 z_in) {
    fe25_2x z;
    for (int i = 0; i < 5; i++) z.v[i] = _mm_set1_epi64x((long long)z_in[i]);
    z = fe25_2x_carry(z);
    fe25_2x t0 = fe25_2x_sq(z);
    fe25_2x t1 = fe25_2x_sq(fe25_2x_sq(t0));
    t1 = fe25_2x_mul(z, t1);
    t0 = fe25_2x_mul(t0, t1);
    fe25_2x t2 = fe25_2x_sq(t0);
    t1 = fe25_2x_mul(t1, t2);
    t2 = fe25_2x_sqn(t1, 5);
    t1 = fe25_2x_mul(t2, t1);
    t2 = fe25_2x_sqn(t1, 10);
    t2 = fe25_2x_mul(t2, t1);
    fe25_2x t3 = fe25_2x_sqn(t2, 20);
    t2 = fe25_2x_mul(t3, t2);
    t2 = fe25_2x_sqn(t2, 10);
    t1 = fe25_2x_mul(t2, t1);
    t2 = fe25_2x_sqn(t1, 50);
    t2 = fe25_2x_mul(t2, t1);
    t3 = fe25_2x_sqn(t2, 100);
    t2 = fe25_2x_mul(t3, t2);
    t2 = fe25_2x_sqn(t2, 50);
    t1 = fe25_2x_mul(t2, t1);
    t1 = fe25_2x_sqn(t1, 5);
    t0 = fe25_2x_mul(t1, t0);
    for (int i = 0; i < 5; i++) out[i] = (uint64_t)_mm_cvtsi128_si64(t0.v[i]);
}

GRACE_TGT_IFMA512_NOINLINE
static void fe25_pow22523_ifma(fe25519 out, const fe25519 z_in) {
    fe25_2x z;
    for (int i = 0; i < 5; i++) z.v[i] = _mm_set1_epi64x((long long)z_in[i]);
    z = fe25_2x_carry(z);
    fe25_2x t0 = fe25_2x_sq(z);
    fe25_2x t1 = fe25_2x_sq(fe25_2x_sq(t0));
    t1 = fe25_2x_mul(z, t1);
    t0 = fe25_2x_mul(t0, t1);
    t0 = fe25_2x_sq(t0);
    t0 = fe25_2x_mul(t1, t0);
    t1 = fe25_2x_sqn(t0, 5);
    t0 = fe25_2x_mul(t1, t0);
    t1 = fe25_2x_sqn(t0, 10);
    t1 = fe25_2x_mul(t1, t0);
    fe25_2x t2 = fe25_2x_sqn(t1, 20);
    t1 = fe25_2x_mul(t2, t1);
    t1 = fe25_2x_sqn(t1, 10);
    t0 = fe25_2x_mul(t1, t0);
    t1 = fe25_2x_sqn(t0, 50);
    t1 = fe25_2x_mul(t1, t0);
    t2 = fe25_2x_sqn(t1, 100);
    t1 = fe25_2x_mul(t2, t1);
    t1 = fe25_2x_sqn(t1, 50);
    t0 = fe25_2x_mul(t1, t0);
    t0 = fe25_2x_sq(fe25_2x_sq(t0));
    t0 = fe25_2x_mul(t0, z);
    for (int i = 0; i < 5; i++) out[i] = (uint64_t)_mm_cvtsi128_si64(t0.v[i]);
}

/* Out-of-line helpers keep inner X25519 loop tiny (zero register spills, 100% uOP-cache resident!) */
GRACE_TGT_IFMA512_NOINLINE
static fe25_4x fe25_4x_mul_call(fe25_4x f, fe25_4x g) { return fe25_4x_mul(f, g); }

GRACE_TGT_IFMA512
static void x25519_raw_ifma(uint8_t out[32], const uint8_t scalar[32], const uint8_t u_coord[32]) {
    uint8_t k[32];
    memcpy(k, scalar, 32);
    k[0] &= 248u;
    k[31] = (uint8_t)((k[31] & 127u) | 64u);

    fe25519 x1s;
    fe25_from_bytes(x1s, u_coord);

    /* P = [x2=1, z2=0, x3=x1, z3=1] */
    fe25_4x P;
    P.v[0] = _mm256_setr_epi64x(1, 0, (long long)x1s[0], 1);
    P.v[1] = _mm256_setr_epi64x(0, 0, (long long)x1s[1], 0);
    P.v[2] = _mm256_setr_epi64x(0, 0, (long long)x1s[2], 0);
    P.v[3] = _mm256_setr_epi64x(0, 0, (long long)x1s[3], 0);
    P.v[4] = _mm256_setr_epi64x(0, 0, (long long)x1s[4], 0);

    fe25_2x X1_2x;
    for (int i = 0; i < 5; i++) X1_2x.v[i] = _mm_set1_epi64x((long long)x1s[i]);

    const __m256i p2_0 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFDAULL);
    const __m256i p2_1 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFFEULL);
    const __m128i m51_128 = _mm_set1_epi64x((long long)FE25519_M51);
    const __m128i v_a24 = _mm_set1_epi64x(121665LL);

    uint64_t swap = 0;
    for (int t = 254; t >= 0; t--) {
        uint64_t kt = (uint64_t)((k[t >> 3] >> (t & 7)) & 1u);
        swap ^= kt;
        __mmask8 smask = (__mmask8)(0u - (unsigned)swap);
        for (int i = 0; i < 5; i++) {
            __m256i sw = _mm256_permute4x64_epi64(P.v[i], 0x4E);
            P.v[i] = _mm256_mask_blend_epi64(smask, P.v[i], sw);
        }
        swap = kt;

        /* S = [A=x2+z2, B=x2-z2, C=x3+z3, D=x3-z3] */
        fe25_4x S;
        for (int i = 0; i < 5; i++) {
            __m256i u = _mm256_permute4x64_epi64(P.v[i], 0xA0);
            __m256i v = _mm256_permute4x64_epi64(P.v[i], 0xF5);
            __m256i addv = _mm256_add_epi64(u, v);
            __m256i subv = _mm256_sub_epi64(_mm256_add_epi64(u, i == 0 ? p2_0 : p2_1), v);
            S.v[i] = _mm256_mask_blend_epi64(0xAu, addv, subv);
        }
        S = fe25_4x_carry(S);

        /* Stage 1: M1 = [AA, BB, DA, CB] */
        fe25_4x F1, G1;
        for (int i = 0; i < 5; i++) {
            F1.v[i] = _mm256_permute4x64_epi64(S.v[i], 0xB4);
            G1.v[i] = _mm256_permute4x64_epi64(S.v[i], 0x44);
        }
        fe25_4x M1 = fe25_4x_mul(F1, G1);

        /* Compute F2 = [AA, E=AA-BB, DA+CB, DA-CB] and fast 4-cycle a24*E (5 madd52!) */
        fe25_4x F2;
        for (int i = 0; i < 5; i++) {
            __m256i u = _mm256_permute4x64_epi64(M1.v[i], 0xA0);
            __m256i v = _mm256_permute4x64_epi64(M1.v[i], 0xF5);
            __m256i addv = _mm256_add_epi64(u, v);
            __m256i subv = _mm256_sub_epi64(_mm256_add_epi64(u, i == 0 ? p2_0 : p2_1), v);
            __m256i t_da = _mm256_mask_blend_epi64(0x8u, addv, subv);
            __m256i t_ae = _mm256_mask_blend_epi64(0x2u, M1.v[i], subv);
            F2.v[i] = _mm256_mask_blend_epi64(0xCu, t_ae, t_da);
        }
        F2 = fe25_4x_carry(F2);

        /* Fast 1-step E * 121665 in lane 1 of XMM, add AA (lane 0), ready BEFORE Stage 2! */
        __m128i el[5], eh[5], ec[5], a24e[5];
        const __m128i z128 = _mm_setzero_si128();
        for (int i = 0; i < 5; i++) {
            __m128i e1 = _mm256_castsi256_si128(F2.v[i]); /* [AA, E] */
            el[i] = _mm_madd52lo_epu64(z128, e1, v_a24);
            eh[i] = _mm_madd52hi_epu64(z128, e1, v_a24);
            ec[i] = _mm_add_epi64(_mm_srli_epi64(el[i], 51), _mm_slli_epi64(eh[i], 1));
        }
        a24e[0] = _mm_add_epi64(_mm_and_si128(el[0], m51_128), ifma2_mul19(ec[4]));
        a24e[1] = _mm_add_epi64(_mm_and_si128(el[1], m51_128), ec[0]);
        a24e[2] = _mm_add_epi64(_mm_and_si128(el[2], m51_128), ec[1]);
        a24e[3] = _mm_add_epi64(_mm_and_si128(el[3], m51_128), ec[2]);
        a24e[4] = _mm_add_epi64(_mm_and_si128(el[4], m51_128), ec[3]);

        /* Build G2 = [BB, AA + a24*E, DA+CB, DA-CB] */
        fe25_4x G2;
        for (int i = 0; i < 5; i++) {
            __m128i f2_lo = _mm256_castsi256_si128(F2.v[i]);          /* [AA, E] */
            __m128i aa_hi = _mm_unpacklo_epi64(f2_lo, f2_lo);         /* [AA, AA] */
            __m128i sum1  = _mm_add_epi64(aa_hi, a24e[i]);            /* lane 1 = AA + a24*E */
            __m128i bb0   = _mm_unpackhi_epi64(_mm256_castsi256_si128(M1.v[i]), _mm256_castsi256_si128(M1.v[i]));
            __m128i g01   = _mm_unpacklo_epi64(bb0, _mm_unpackhi_epi64(sum1, sum1)); /* [BB, AA+a24*E] */
            G2.v[i] = _mm256_set_m128i(_mm256_extracti128_si256(F2.v[i], 1), g01);
        }
        G2 = fe25_4x_carry(G2);

        /* Stage 2: M2 = [X2_new, Z2_new, X3_new, Z3_sq] — 3 of 4 outputs ALREADY DONE! */
        fe25_4x M2 = fe25_4x_mul(F2, G2);

        /* Stage 3: ONLY Z3_new = X1 * Z3_sq (single XMM lane!) */
        fe25_2x Z3_in;
        for (int i = 0; i < 5; i++) {
            __m128i hi = _mm256_extracti128_si256(M2.v[i], 1); /* [X3_new, Z3_sq] */
            Z3_in.v[i] = _mm_unpackhi_epi64(hi, hi);           /* [Z3_sq, Z3_sq] */
        }
        fe25_2x Z3_out = fe25_2x_mul(Z3_in, X1_2x);

        for (int i = 0; i < 5; i++) {
            __m128i hi = _mm_unpacklo_epi64(_mm256_extracti128_si256(M2.v[i], 1), Z3_out.v[i]);
            P.v[i] = _mm256_inserti128_si256(M2.v[i], hi, 1);
        }
    }
    __mmask8 smask = (__mmask8)(0u - (unsigned)swap);
    for (int i = 0; i < 5; i++) {
        __m256i sw = _mm256_permute4x64_epi64(P.v[i], 0x4E);
        P.v[i] = _mm256_mask_blend_epi64(smask, P.v[i], sw);
    }

    fe25519 x2, z2, z2_inv;
    for (int i = 0; i < 5; i++) {
        uint64_t lanes[4];
        _mm256_storeu_si256((__m256i *)lanes, P.v[i]);
        x2[i] = lanes[0];
        z2[i] = lanes[1];
    }
    fe25_inv(z2_inv, z2);
    fe25_mul(x2, x2, z2_inv);
    fe25_to_bytes(out, x2);
}
#endif

static void x25519_raw(uint8_t out[32], const uint8_t scalar[32], const uint8_t u_coord[32]) {
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (grace_has_avx512_ifma()) {
        x25519_raw_ifma(out, scalar, u_coord);
        return;
    }
#endif
    uint8_t k[32];
    memcpy(k, scalar, 32);
    k[0] &= 248u;
    k[31] = (uint8_t)((k[31] & 127u) | 64u);

    fe25519 x1, x2, z2, x3, z3;
    fe25_from_bytes(x1, u_coord);
    fe25_one(x2); fe25_zero(z2);
    fe25_copy(x3, x1); fe25_one(z3);

    uint64_t swap = 0;
    for (int t = 254; t >= 0; t--) {
        uint64_t kt = (uint64_t)((k[t >> 3] >> (t & 7)) & 1u);
        swap ^= kt;
        fe25_cswap(x2, x3, swap);
        fe25_cswap(z2, z3, swap);
        swap = kt;

        fe25519 a, aa, b, bb, e, c, d, da, cb;
        fe25_add(a, x2, z2);
        fe25_sq(aa, a);
        fe25_sub_weak(b, x2, z2);
        fe25_sq(bb, b);
        fe25_sub_weak(e, aa, bb);
        fe25_add(c, x3, z3);
        fe25_sub_weak(d, x3, z3);
        fe25_mul(da, d, a);
        fe25_mul(cb, c, b);
        fe25_add(x3, da, cb);
        fe25_sq(x3, x3);
        fe25_sub_weak(z3, da, cb);
        fe25_sq(z3, z3);
        fe25_mul(z3, x1, z3);
        fe25_mul(x2, aa, bb);
        fe25_mul121665(z2, e);
        fe25_add(z2, aa, z2);
        fe25_mul(z2, e, z2);
    }
    fe25_cswap(x2, x3, swap);
    fe25_cswap(z2, z3, swap);

    fe25519 z2_inv;
    fe25_inv(z2_inv, z2);
    fe25_mul(x2, x2, z2_inv);
    fe25_to_bytes(out, x2);
}

GraceBytes *grace_crypto_x25519(GraceBytes *scalar, GraceBytes *u_coord) {
    if (!scalar || !u_coord || scalar->len < 32 || u_coord->len < 32) {
        grace_trap("invalid_input", "X25519 requires 32-byte scalar and u-coordinate");
    }
    GraceBytes *out = grace_bytes_with_capacity(32);
    out->len = 32;
    x25519_raw(out->data, scalar->data, u_coord->data);
    return out;
}

/* Fast X25519 basepoint keygen via precomputed Ed25519 comb table + birational map u = (Z+Y)/(Z-Y) (~3us!) */
static void x25519_base_raw(uint8_t out[32], const uint8_t scalar[32]);

GraceBytes *grace_crypto_x25519_public_key(GraceBytes *scalar) {
    if (!scalar || scalar->len < 32) {
        grace_trap("invalid_input", "X25519 requires 32-byte scalar");
    }
    GraceBytes *out = grace_bytes_with_capacity(32);
    out->len = 32;
    x25519_base_raw(out->data, scalar->data);
    return out;
}

/* --- Ed25519 (RFC 8032): Precomputed 32x8 Basepoint Comb + 6-bit/5-bit wNAF Straus Verify --- */

static const fe25519 ED_D      = { 0x34dca135978a3ULL, 0x1a8283b156ebdULL, 0x5e7a26001c029ULL, 0x739c663a03cbbULL, 0x52036cee2b6ffULL };
static const fe25519 ED_D2     = { 0x69b9426b2f159ULL, 0x35050762add7aULL, 0x3cf44c0038052ULL, 0x6738cc7407977ULL, 0x2406d9dc56dffULL };
static const fe25519 ED_SQRTM1 = { 0x61b274a0ea0b0ULL, 0x0d5a5fc8f189dULL, 0x7ef5e9cbd0c60ULL, 0x78595a6804c9eULL, 0x2b8324804fc1dULL };
static const fe25519 ED_BX     = { 0x62d608f25d51aULL, 0x412a4b4f6592aULL, 0x75b7171a4b31dULL, 0x1ff60527118feULL, 0x216936d3cd6e5ULL };
static const fe25519 ED_BY     = { 0x6666666666658ULL, 0x4ccccccccccccULL, 0x1999999999999ULL, 0x3333333333333ULL, 0x6666666666666ULL };

typedef struct { fe25519 X, Y, Z; } ge_p2;
typedef struct { fe25519 X, Y, Z, T; } ge_p3;
typedef struct { fe25519 X, Y, Z, T; } ge_p1p1;
typedef struct { fe25519 yplusx, yminusx, xy2d; } ge_precomp;
typedef struct { fe25519 YplusX, YminusX, Z, T2d; } ge_cached;

static inline void ge_p2_zero(ge_p2 *h) { fe25_zero(h->X); fe25_one(h->Y); fe25_one(h->Z); }
static inline void ge_p3_zero(ge_p3 *h) { fe25_zero(h->X); fe25_one(h->Y); fe25_one(h->Z); fe25_zero(h->T); }

static inline void ge_p1p1_to_p2(ge_p2 *r, const ge_p1p1 *p) {
    fe25_mul(r->X, p->X, p->T);
    fe25_mul(r->Y, p->Y, p->Z);
    fe25_mul(r->Z, p->Z, p->T);
}

static inline void ge_p1p1_to_p3(ge_p3 *r, const ge_p1p1 *p) {
    fe25_mul(r->X, p->X, p->T);
    fe25_mul(r->Y, p->Y, p->Z);
    fe25_mul(r->Z, p->Z, p->T);
    fe25_mul(r->T, p->X, p->Y);
}

static inline void ge_p3_to_p2(ge_p2 *r, const ge_p3 *p) {
    fe25_copy(r->X, p->X); fe25_copy(r->Y, p->Y); fe25_copy(r->Z, p->Z);
}

static inline void ge_p3_to_cached(ge_cached *r, const ge_p3 *p) {
    fe25_add(r->YplusX, p->Y, p->X); fe25_carry(r->YplusX);
    fe25_sub(r->YminusX, p->Y, p->X);
    fe25_copy(r->Z, p->Z);
    fe25_mul(r->T2d, p->T, ED_D2);
}

static inline void ge_p2_dbl(ge_p1p1 *r, const ge_p2 *p) {
    fe25519 t0, xx, yy, b, a;
    fe25_sq(xx, p->X);
    fe25_sq(yy, p->Y);
    fe25_sq(b, p->Z);
    fe25_add(b, b, b);
    fe25_add(a, p->X, p->Y);
    fe25_sq(t0, a);
    fe25_add(r->Y, yy, xx);
    fe25_sub(r->Z, yy, xx);
    fe25_sub(r->X, t0, r->Y);
    fe25_sub(r->T, b, r->Z);
}

static inline void ge_p3_dbl(ge_p1p1 *r, const ge_p3 *p) {
    ge_p2 q;
    ge_p3_to_p2(&q, p);
    ge_p2_dbl(r, &q);
}

static inline void ge_madd(ge_p1p1 *r, const ge_p3 *p, const ge_precomp *q) {
    fe25519 t0, a, b, c, d;
    fe25_add(t0, p->Y, p->X); fe25_mul(a, t0, q->yplusx);
    fe25_sub_weak(t0, p->Y, p->X); fe25_mul(b, t0, q->yminusx);
    fe25_mul(c, p->T, q->xy2d);
    fe25_add(d, p->Z, p->Z);
    fe25_sub(r->X, a, b);
    fe25_add(r->Y, a, b);
    fe25_add(r->Z, d, c);
    fe25_sub(r->T, d, c);
}

static inline void ge_msub(ge_p1p1 *r, const ge_p3 *p, const ge_precomp *q) {
    fe25519 t0, a, b, c, d;
    fe25_add(t0, p->Y, p->X); fe25_mul(a, t0, q->yminusx);
    fe25_sub_weak(t0, p->Y, p->X); fe25_mul(b, t0, q->yplusx);
    fe25_mul(c, p->T, q->xy2d);
    fe25_add(d, p->Z, p->Z);
    fe25_sub(r->X, a, b);
    fe25_add(r->Y, a, b);
    fe25_sub(r->Z, d, c);
    fe25_add(r->T, d, c);
}

static inline void ge_add(ge_p1p1 *r, const ge_p3 *p, const ge_cached *q) {
    fe25519 t0, a, b, c, d;
    fe25_add(t0, p->Y, p->X); fe25_mul(a, t0, q->YplusX);
    fe25_sub_weak(t0, p->Y, p->X); fe25_mul(b, t0, q->YminusX);
    fe25_mul(c, p->T, q->T2d);
    fe25_mul(d, p->Z, q->Z);
    fe25_add(d, d, d);
    fe25_sub(r->X, a, b);
    fe25_add(r->Y, a, b);
    fe25_add(r->Z, d, c);
    fe25_sub(r->T, d, c);
}

static inline void ge_sub(ge_p1p1 *r, const ge_p3 *p, const ge_cached *q) {
    fe25519 t0, a, b, c, d;
    fe25_add(t0, p->Y, p->X); fe25_mul(a, t0, q->YminusX);
    fe25_sub_weak(t0, p->Y, p->X); fe25_mul(b, t0, q->YplusX);
    fe25_mul(c, p->T, q->T2d);
    fe25_mul(d, p->Z, q->Z);
    fe25_add(d, d, d);
    fe25_sub(r->X, a, b);
    fe25_add(r->Y, a, b);
    fe25_sub(r->Z, d, c);
    fe25_add(r->T, d, c);
}

static void ge_p3_to_precomp(ge_precomp *out, const ge_p3 *p) {
    fe25519 zi, x, y, xy;
    fe25_inv(zi, p->Z);
    fe25_mul(x, p->X, zi);
    fe25_mul(y, p->Y, zi);
    fe25_add(out->yplusx, y, x); fe25_carry(out->yplusx);
    fe25_sub(out->yminusx, y, x);
    fe25_mul(xy, x, y);
    fe25_mul(out->xy2d, xy, ED_D2);
}

static ge_precomp g_ed_base[32][8];
static ge_precomp g_ed_bi[16]; /* [1, 3, ..., 31] * B for 6-bit wNAF verify */
static _Atomic int g_ed_tables_state = 0; /* 0 = uninit, 1 = building, 2 = ready */

static void ed25519_ensure_tables(void) {
    if (__builtin_expect(atomic_load_explicit(&g_ed_tables_state, memory_order_acquire) == 2, 1)) return;
    int expected = 0;
    if (!atomic_compare_exchange_strong(&g_ed_tables_state, &expected, 1)) {
        while (atomic_load_explicit(&g_ed_tables_state, memory_order_acquire) != 2) {}
        return;
    }
    ge_p3 B;
    fe25_copy(B.X, ED_BX);
    fe25_copy(B.Y, ED_BY);
    fe25_one(B.Z);
    fe25_mul(B.T, B.X, B.Y);

    /* Build g_ed_base[32][8]: g_ed_base[i][j] = (j+1) * 16^(2*i) * B */
    ge_p3 cur = B;
    for (int i = 0; i < 32; i++) {
        ge_cached cur_c;
        ge_p3_to_cached(&cur_c, &cur);
        ge_p3 acc = cur;
        for (int j = 0; j < 8; j++) {
            ge_p3_to_precomp(&g_ed_base[i][j], &acc);
            if (j < 7) {
                ge_p1p1 t;
                ge_add(&t, &acc, &cur_c);
                ge_p1p1_to_p3(&acc, &t);
            }
        }
        if (i < 31) {
            /* cur = 256 * cur (8 doublings) */
            for (int d = 0; d < 8; d++) {
                ge_p1p1 t;
                ge_p3_dbl(&t, &cur);
                ge_p1p1_to_p3(&cur, &t);
            }
        }
    }

    /* Build g_ed_bi[0..15] = (2*j + 1) * B */
    ge_p1p1 t;
    ge_p3 B2;
    ge_p3_dbl(&t, &B);
    ge_p1p1_to_p3(&B2, &t);
    ge_cached B2c;
    ge_p3_to_cached(&B2c, &B2);
    ge_p3 odd = B;
    for (int j = 0; j < 16; j++) {
        ge_p3_to_precomp(&g_ed_bi[j], &odd);
        if (j < 15) {
            ge_add(&t, &odd, &B2c);
            ge_p1p1_to_p3(&odd, &t);
        }
    }
    atomic_store_explicit(&g_ed_tables_state, 2, memory_order_release);
}

static inline void ge_precomp_cmov(ge_precomp *t, const ge_precomp *u, uint64_t b) {
    fe25_cmov(t->yplusx, u->yplusx, b);
    fe25_cmov(t->yminusx, u->yminusx, b);
    fe25_cmov(t->xy2d, u->xy2d, b);
}

static void ge_select(ge_precomp *t, int pos, int8_t b) {
    uint64_t bneg = (uint64_t)((uint8_t)b >> 7);
    uint64_t babs = (uint64_t)(b - (((-(int64_t)bneg) & b) << 1));
    fe25_one(t->yplusx);
    fe25_one(t->yminusx);
    fe25_zero(t->xy2d);
    for (uint64_t j = 1; j <= 8; j++) {
        uint64_t eq = ((babs ^ j) - 1ULL) >> 63;
        ge_precomp_cmov(t, &g_ed_base[pos][j - 1], eq);
    }
    ge_precomp minust;
    fe25_copy(minust.yplusx, t->yminusx);
    fe25_copy(minust.yminusx, t->yplusx);
    fe25_neg(minust.xy2d, t->xy2d);
    ge_precomp_cmov(t, &minust, bneg);
}

static void ge_scalarmult_base(ge_p3 *h, const uint8_t a[32]) {
    ed25519_ensure_tables();
    int8_t e[64];
    for (int i = 0; i < 32; i++) {
        e[2 * i]     = (int8_t)(a[i] & 15);
        e[2 * i + 1] = (int8_t)((a[i] >> 4) & 15);
    }
    int8_t carry = 0;
    for (int i = 0; i < 63; i++) {
        e[i] = (int8_t)(e[i] + carry);
        carry = (int8_t)((e[i] + 8) >> 4);
        e[i] = (int8_t)(e[i] - (carry << 4));
    }
    e[63] = (int8_t)(e[63] + carry);

    ge_p3_zero(h);
    ge_p1p1 r;
    ge_p2 s;
    ge_precomp t;
    for (int i = 1; i < 64; i += 2) {
        ge_select(&t, i >> 1, e[i]);
        ge_madd(&r, h, &t);
        ge_p1p1_to_p3(h, &r);
    }
    ge_p3_dbl(&r, h); ge_p1p1_to_p2(&s, &r);
    ge_p2_dbl(&r, &s); ge_p1p1_to_p2(&s, &r);
    ge_p2_dbl(&r, &s); ge_p1p1_to_p2(&s, &r);
    ge_p2_dbl(&r, &s); ge_p1p1_to_p3(h, &r);
    for (int i = 0; i < 64; i += 2) {
        ge_select(&t, i >> 1, e[i]);
        ge_madd(&r, h, &t);
        ge_p1p1_to_p3(h, &r);
    }
}

static void ge_p3_to_bytes(uint8_t s[32], const ge_p3 *h) {
    fe25519 zi, x, y;
    fe25_inv(zi, h->Z);
    fe25_mul(x, h->X, zi);
    fe25_mul(y, h->Y, zi);
    uint8_t xb[32];
    fe25_to_bytes(xb, x);
    fe25_to_bytes(s, y);
    s[31] = (uint8_t)((s[31] & 127u) | ((xb[0] & 1u) << 7));
}

static void ge_p2_to_bytes(uint8_t s[32], const ge_p2 *h) {
    fe25519 zi, x, y;
    fe25_inv(zi, h->Z);
    fe25_mul(x, h->X, zi);
    fe25_mul(y, h->Y, zi);
    uint8_t xb[32];
    fe25_to_bytes(xb, x);
    fe25_to_bytes(s, y);
    s[31] = (uint8_t)((s[31] & 127u) | ((xb[0] & 1u) << 7));
}

/* Decompresses Ed25519 point and returns NEGATED point (-A) for verify ([S]B + [k](-A)) */
static int ge_frombytes_negate_vartime(ge_p3 *h, const uint8_t s[32]) {
    uint64_t w0, w1, w2, w3;
    memcpy(&w0, s, 8); memcpy(&w1, s+8, 8); memcpy(&w2, s+16, 8); memcpy(&w3, s+24, 8);
    uint64_t y_hi = w3 & 0x7fffffffffffffffULL;
    if (y_hi == 0x7fffffffffffffffULL && w2 == ~0ULL && w1 == ~0ULL && w0 >= (uint64_t)-19LL) {
        return 0;
    }
    uint8_t x_sign = (uint8_t)((s[31] >> 7) & 1u);
    fe25_from_bytes(h->Y, s);
    fe25_one(h->Z);

    fe25519 y2, u, v, v3, uv7, chk;
    fe25_sq(y2, h->Y);
    fe25_sub(u, y2, h->Z);           /* u = y^2 - 1 */
    fe25_mul(v, ED_D, y2);
    fe25_add(v, v, h->Z);            /* v = d*y^2 + 1 */
    fe25_sq(v3, v); fe25_mul(v3, v3, v);
    fe25_sq(uv7, v3); fe25_mul(uv7, uv7, v); fe25_mul(uv7, uv7, u);
    fe25_pow22523(h->X, uv7);
    fe25_mul(h->X, h->X, u);
    fe25_mul(h->X, h->X, v3);        /* candidate x */

    fe25_sq(chk, h->X);
    fe25_mul(chk, chk, v);
    uint8_t chkb[32], ub[32];
    fe25_to_bytes(chkb, chk);
    fe25_to_bytes(ub, u);
    if (memcmp(chkb, ub, 32) != 0) {
        fe25519 neg_u;
        fe25_neg(neg_u, u);
        fe25_to_bytes(ub, neg_u);
        if (memcmp(chkb, ub, 32) != 0) return 0;
        fe25_mul(h->X, h->X, ED_SQRTM1);
    }
    uint8_t xb[32];
    fe25_to_bytes(xb, h->X);
    uint8_t any = 0;
    for (int i = 0; i < 32; i++) any |= xb[i];
    if (any == 0 && x_sign == 1) return 0;
    /* Negate X compared to normal decode: if (xb[0]&1) == x_sign, negate! */
    if ((xb[0] & 1u) == x_sign) {
        fe25_neg(h->X, h->X);
    }
    fe25_mul(h->T, h->X, h->Y);
    return 1;
}

/* Fast 512-bit scalar reduction modulo Ed25519 group order L (verified exact!) */
static void ed_sc_reduce64(uint8_t out[32], const uint8_t in[64]) {
    typedef unsigned __int128 u128;
    static const uint64_t L[4]    = { 0x5812631a5cf5d3edULL, 0x14def9dea2f79cd6ULL, 0ULL, 0x1000000000000000ULL };
    static const uint64_t R256[4] = { 0xd6ec31748d98951dULL, 0xc6ef5bf4737dcf70ULL, 0xfffffffffffffffeULL, 0x0fffffffffffffffULL };
    static const uint64_t R384[4] = { 0x39822129a02a6271ULL, 0xb64a7f435e4fdd95ULL, 0x7ed9ce5a30a2c131ULL, 0x02106215d086329aULL };
    uint64_t x[8];
    memcpy(x, in, 64);

    /* S = x[0..3] + x[4..5]*R256 + x[6..7]*R384 (at most 381 bits -> 6 limbs) */
    uint64_t s[6] = { x[0], x[1], x[2], x[3], 0, 0 };
    for (int i = 0; i < 2; i++) {
        uint64_t xi = x[4 + i];
        u128 carry = 0;
        for (int j = 0; j < 4; j++) {
            u128 p = (u128)xi * R256[j] + s[i + j] + carry;
            s[i + j] = (uint64_t)p;
            carry = p >> 64;
        }
        u128 sum = (u128)s[i + 4] + carry;
        s[i + 4] = (uint64_t)sum;
        if (i == 0) s[5] += (uint64_t)(sum >> 64);
    }
    for (int i = 0; i < 2; i++) {
        uint64_t xi = x[6 + i];
        u128 carry = 0;
        for (int j = 0; j < 4; j++) {
            u128 p = (u128)xi * R384[j] + s[i + j] + carry;
            s[i + j] = (uint64_t)p;
            carry = p >> 64;
        }
        u128 sum = (u128)s[i + 4] + carry;
        s[i + 4] = (uint64_t)sum;
        if (i == 0) s[5] += (uint64_t)(sum >> 64);
    }

    /* q = S >> 252 (at most 129 bits -> 3 limbs q0, q1, q2) */
    uint64_t q0 = (s[3] >> 60) | (s[4] << 4);
    uint64_t q1 = (s[4] >> 60) | (s[5] << 4);
    uint64_t q2 = (s[5] >> 60);

    /* prod = q * L_lo (at most 254 bits -> 4 limbs) */
    u128 p0 = (u128)q0 * L[0];
    uint64_t ql0 = (uint64_t)p0;
    u128 p1 = (u128)q0 * L[1] + (u128)q1 * L[0] + (p0 >> 64);
    uint64_t ql1 = (uint64_t)p1;
    u128 p2 = (u128)q1 * L[1] + (u128)q2 * L[0] + (p1 >> 64);
    uint64_t ql2 = (uint64_t)p2;
    uint64_t ql3 = (uint64_t)((u128)q2 * L[1] + (p2 >> 64));

    /* R = (S & (2^252 - 1)) + 4*L - q*L_lo -> strictly in [2.5*L, 5*L) < 2^255 */
    uint64_t r[4] = { s[0], s[1], s[2], s[3] & 0x0fffffffffffffffULL };
    /* Add 4 * L */
    u128 ac = 0;
    for (int i = 0; i < 4; i++) {
        u128 v = (u128)r[i] + ((u128)L[i] << 2) + ac;
        r[i] = (uint64_t)v;
        ac = v >> 64;
    }
    /* Subtract q*L_lo */
    uint64_t ql[4] = { ql0, ql1, ql2, ql3 };
    uint64_t borrow = 0;
    for (int i = 0; i < 4; i++) {
        u128 sub = (u128)ql[i] + borrow;
        borrow = ((u128)r[i] < sub) ? 1ULL : 0ULL;
        r[i] = (uint64_t)((u128)r[i] - sub);
    }

    /* Constant-time subtract L up to 5 times so r < L */
    for (int step = 0; step < 5; step++) {
        uint64_t tmp[4], br = 0;
        for (int i = 0; i < 4; i++) {
            u128 sub = (u128)L[i] + br;
            br = ((u128)r[i] < sub) ? 1ULL : 0ULL;
            tmp[i] = (uint64_t)((u128)r[i] - sub);
        }
        uint64_t take = br - 1ULL; /* ~0ULL if r >= L (br==0), 0 if r < L (br==1) */
        for (int i = 0; i < 4; i++) r[i] = (r[i] & ~take) | (tmp[i] & take);
    }
    memcpy(out, r, 32);
}

static void ed_sc_muladd(uint8_t out[32], const uint8_t a[32], const uint8_t b[32], const uint8_t c[32]) {
    typedef unsigned __int128 u128;
    uint64_t av[4], bv[4], cv[4], acc[8];
    memcpy(av, a, 32); memcpy(bv, b, 32); memcpy(cv, c, 32);
    memset(acc, 0, sizeof(acc));
    for (int i = 0; i < 4; i++) {
        u128 carry = 0;
        for (int j = 0; j < 4; j++) {
            u128 p = (u128)av[i] * bv[j] + acc[i + j] + carry;
            acc[i + j] = (uint64_t)p;
            carry = p >> 64;
        }
        acc[i + 4] += (uint64_t)carry;
    }
    u128 ac = 0;
    for (int i = 0; i < 8; i++) {
        u128 v = (u128)acc[i] + (i < 4 ? cv[i] : 0ULL) + ac;
        acc[i] = (uint64_t)v;
        ac = v >> 64;
    }
    uint8_t wide[64];
    memcpy(wide, acc, 64);
    ed_sc_reduce64(out, wide);
}

static void ed_wnaf(int8_t r[256], const uint8_t a[32], int w) {
    uint8_t bits[257];
    for (int i = 0; i < 256; i++) bits[i] = (uint8_t)((a[i >> 3] >> (i & 7)) & 1u);
    bits[256] = 0;
    int half = 1 << (w - 1);
    memset(r, 0, 256);
    int i = 0;
    while (i < 256) {
        if (!bits[i]) { i++; continue; }
        int val = 0;
        for (int b = 0; b < w && (i + b) <= 256; b++) val |= (int)bits[i + b] << b;
        if (val >= half) {
            val -= (1 << w);
            int j = i + w;
            while (j <= 256 && bits[j] == 1) { bits[j] = 0; j++; }
            if (j <= 256) bits[j] = 1;
        }
        r[i] = (int8_t)val;
        i += w;
    }
}

/* Computes R = [b]B + [a]A (vartime, 5-bit wNAF for A + 6-bit wNAF for B) */
static void ge_double_scalarmult_vartime(ge_p2 *r, const uint8_t a[32], const ge_p3 *A, const uint8_t b[32]) {
    ed25519_ensure_tables();
    int8_t anaf[256], bnaf[256];
    ed_wnaf(anaf, a, 5);
    ed_wnaf(bnaf, b, 6);

    /* Precompute Ai[0..7] = [1, 3, 5, 7, 9, 11, 13, 15] * A */
    ge_cached Ai[8];
    ge_p1p1 t;
    ge_p3 A2, cur;
    ge_p3_to_cached(&Ai[0], A);
    ge_p3_dbl(&t, A); ge_p1p1_to_p3(&A2, &t);
    ge_cached A2c; ge_p3_to_cached(&A2c, &A2);
    cur = *A;
    for (int j = 1; j < 8; j++) {
        ge_add(&t, &cur, &A2c);
        ge_p1p1_to_p3(&cur, &t);
        ge_p3_to_cached(&Ai[j], &cur);
    }

    int top = 255;
    while (top >= 0 && anaf[top] == 0 && bnaf[top] == 0) top--;
    ge_p2_zero(r);
    ge_p3 u;
    for (int i = top; i >= 0; i--) {
        ge_p2_dbl(&t, r);
        int8_t ai = anaf[i], bi = bnaf[i];
        if (ai != 0) {
            ge_p1p1_to_p3(&u, &t);
            if (ai > 0) ge_add(&t, &u, &Ai[(ai - 1) >> 1]);
            else        ge_sub(&t, &u, &Ai[(-ai - 1) >> 1]);
        }
        if (bi != 0) {
            ge_p1p1_to_p3(&u, &t);
            if (bi > 0) ge_madd(&t, &u, &g_ed_bi[(bi - 1) >> 1]);
            else        ge_msub(&t, &u, &g_ed_bi[(-bi - 1) >> 1]);
        }
        ge_p1p1_to_p2(r, &t);
    }
}

/* 1-entry thread-local expanded Ed25519 signing key cache (matches Go/Rust Ed25519KeyPair!) */
typedef struct {
    uint8_t seed[32];
    uint8_t a[32];
    uint8_t prefix[32];
    uint8_t pub[32];
    int valid;
} GraceEdSignCache;

static _Thread_local GraceEdSignCache g_ed_sign_cache;

#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
/* ---- 4-Way AVX-512-IFMA Ed25519 Point Ops (1 fe25_4x = [X, Y, Z, T]!) ---- */
static fe25_4x g_ed_base_4x[32][8];
static fe25_4x g_ed_bi_4x[16];
static _Atomic int g_ed_ifma_ready = 0;

GRACE_TGT_IFMA512
static inline fe25_4x fe25_4x_pack_precomp(const ge_precomp *q) {
    fe25_4x out;
    for (int i = 0; i < 5; i++) {
        out.v[i] = _mm256_setr_epi64x(
            (long long)q->yplusx[i], (long long)q->yminusx[i],
            i == 0 ? 2LL : 0LL, (long long)q->xy2d[i]);
    }
    return fe25_4x_carry(out);
}

GRACE_TGT_IFMA512
static void ed25519_ensure_ifma_tables(void) {
    if (__builtin_expect(atomic_load_explicit(&g_ed_ifma_ready, memory_order_acquire) == 2, 1)) return;
    ed25519_ensure_tables();
    int exp = 0;
    if (!atomic_compare_exchange_strong(&g_ed_ifma_ready, &exp, 1)) {
        while (atomic_load_explicit(&g_ed_ifma_ready, memory_order_acquire) != 2) {}
        return;
    }
    for (int i = 0; i < 32; i++) {
        for (int j = 0; j < 8; j++) g_ed_base_4x[i][j] = fe25_4x_pack_precomp(&g_ed_base[i][j]);
    }
    for (int j = 0; j < 16; j++) g_ed_bi_4x[j] = fe25_4x_pack_precomp(&g_ed_bi[j]);
    atomic_store_explicit(&g_ed_ifma_ready, 2, memory_order_release);
}

GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) fe25_4x ge4_p1p1_to_p3(fe25_4x p) {
    fe25_4x F, G;
    for (int i = 0; i < 5; i++) {
        F.v[i] = _mm256_permute4x64_epi64(p.v[i], 0x24); /* [X, Y, Z, X] */
        G.v[i] = _mm256_permute4x64_epi64(p.v[i], 0x7B); /* [T, Z, T, Y] */
    }
    return fe25_4x_mul(F, G);
}

GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) fe25_4x ge4_dbl_p1p1(fe25_4x p) {
    const __m256i p2_0 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFDAULL);
    const __m256i p2_1 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFFEULL);
    const __m256i p4_0 = _mm256_set1_epi64x((long long)0x1FFFFFFFFFFFB4ULL);
    const __m256i p4_1 = _mm256_set1_epi64x((long long)0x1FFFFFFFFFFFFCULL);
    fe25_4x V;
    for (int i = 0; i < 5; i++) {
        __m256i px = _mm256_permute4x64_epi64(p.v[i], 0x00);
        __m256i py = _mm256_permute4x64_epi64(p.v[i], 0x55);
        V.v[i] = _mm256_mask_blend_epi64(0x8u, p.v[i], _mm256_add_epi64(px, py));
    }
    V = fe25_4x_carry(V);
    fe25_4x S = fe25_4x_sq(V); /* [XX, YY, ZZ, (X+Y)^2] using 15-mul squaring! */

    fe25_4x r;
    for (int i = 0; i < 5; i++) {
        __m256i xx = _mm256_permute4x64_epi64(S.v[i], 0x00);
        __m256i yy = _mm256_permute4x64_epi64(S.v[i], 0x55);
        __m256i zz2 = _mm256_slli_epi64(_mm256_permute4x64_epi64(S.v[i], 0xAA), 1);
        __m256i aa = _mm256_permute4x64_epi64(S.v[i], 0xFF);
        __m256i ypx = _mm256_add_epi64(yy, xx);
        __m256i ymx = _mm256_sub_epi64(_mm256_add_epi64(yy, i == 0 ? p2_0 : p2_1), xx);
        __m256i p4 = (i == 0 ? p4_0 : p4_1);
        __m256i rx = _mm256_sub_epi64(_mm256_add_epi64(aa, p4), ypx);
        __m256i rt = _mm256_sub_epi64(_mm256_add_epi64(zz2, p4), ymx);
        __m256i t01 = _mm256_mask_blend_epi64(0x2u, rx, ypx);
        __m256i t23 = _mm256_mask_blend_epi64(0x8u, ymx, rt);
        r.v[i] = _mm256_mask_blend_epi64(0xCu, t01, t23);
    }
    return fe25_4x_carry(r);
}

GRACE_TGT_IFMA512
static inline __attribute__((always_inline)) fe25_4x ge4_add_p1p1(fe25_4x p, fe25_4x q, int is_sub) {
    const __m256i p2_0 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFDAULL);
    const __m256i p2_1 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFFEULL);
    fe25_4x P_prep;
    for (int i = 0; i < 5; i++) {
        __m256i px = _mm256_permute4x64_epi64(p.v[i], 0x00);
        __m256i py = _mm256_permute4x64_epi64(p.v[i], 0x55);
        __m256i ypx = _mm256_add_epi64(py, px);
        __m256i ymx = _mm256_sub_epi64(_mm256_add_epi64(py, i == 0 ? p2_0 : p2_1), px);
        __m256i p01 = _mm256_mask_blend_epi64(0x2u, ypx, ymx);
        P_prep.v[i] = _mm256_mask_blend_epi64(0xCu, p01, p.v[i]);
    }
    P_prep = fe25_4x_carry(P_prep);
    if (is_sub) {
        for (int i = 0; i < 5; i++) q.v[i] = _mm256_permute4x64_epi64(q.v[i], 0xE1);
    }
    fe25_4x M = fe25_4x_mul(P_prep, q); /* [A, B, D, C] */
    __mmask8 bmask = is_sub ? 0x5u : 0x9u;
    fe25_4x r;
    for (int i = 0; i < 5; i++) {
        __m256i u = _mm256_permute4x64_epi64(M.v[i], 0xA0);
        __m256i v = _mm256_permute4x64_epi64(M.v[i], 0xF5);
        __m256i addv = _mm256_add_epi64(u, v);
        __m256i subv = _mm256_sub_epi64(_mm256_add_epi64(u, i == 0 ? p2_0 : p2_1), v);
        r.v[i] = _mm256_mask_blend_epi64(bmask, addv, subv);
    }
    return fe25_4x_carry(r);
}

/* Constant-time table lookup + fused madd/msub (no branch on sign!) */
GRACE_TGT_IFMA512
static inline fe25_4x ge4_madd_signed_ct(fe25_4x p, int pos, int8_t b) {
    uint64_t bneg = (uint64_t)((uint8_t)b >> 7);
    uint64_t babs = (uint64_t)(b - (((-(int64_t)bneg) & b) << 1));
    fe25_4x q;
    q.v[0] = _mm256_setr_epi64x(1, 1, 2, 0);
    for (int i = 1; i < 5; i++) q.v[i] = _mm256_setzero_si256();
    for (uint64_t j = 1; j <= 8; j++) {
        __mmask8 eq = (__mmask8)(0u - (unsigned)(((babs ^ j) - 1ULL) >> 63));
        for (int i = 0; i < 5; i++) q.v[i] = _mm256_mask_blend_epi64(eq, q.v[i], g_ed_base_4x[pos][j - 1].v[i]);
    }
    /* Conditionally swap lanes 0<->1 of q when bneg == 1 */
    __mmask8 nmask = (__mmask8)(0u - (unsigned)bneg);
    for (int i = 0; i < 5; i++) {
        __m256i qsw = _mm256_permute4x64_epi64(q.v[i], 0xE1);
        q.v[i] = _mm256_mask_blend_epi64(nmask, q.v[i], qsw);
    }
    const __m256i p2_0 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFDAULL);
    const __m256i p2_1 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFFEULL);
    fe25_4x P_prep;
    for (int i = 0; i < 5; i++) {
        __m256i px = _mm256_permute4x64_epi64(p.v[i], 0x00);
        __m256i py = _mm256_permute4x64_epi64(p.v[i], 0x55);
        __m256i ypx = _mm256_add_epi64(py, px);
        __m256i ymx = _mm256_sub_epi64(_mm256_add_epi64(py, i == 0 ? p2_0 : p2_1), px);
        __m256i p01 = _mm256_mask_blend_epi64(0x2u, ypx, ymx);
        P_prep.v[i] = _mm256_mask_blend_epi64(0xCu, p01, p.v[i]);
    }
    P_prep = fe25_4x_carry(P_prep);
    fe25_4x M = fe25_4x_mul(P_prep, q);
    /* bneg==0 -> mask 0x9 (lanes 0,3 sub); bneg==1 -> mask 0x5 (lanes 0,2 sub) */
    __mmask8 bmask = (__mmask8)(0x9u ^ ((unsigned)bneg * 0xCu));
    fe25_4x r;
    for (int i = 0; i < 5; i++) {
        __m256i u = _mm256_permute4x64_epi64(M.v[i], 0xA0);
        __m256i v = _mm256_permute4x64_epi64(M.v[i], 0xF5);
        __m256i addv = _mm256_add_epi64(u, v);
        __m256i subv = _mm256_sub_epi64(_mm256_add_epi64(u, i == 0 ? p2_0 : p2_1), v);
        r.v[i] = _mm256_mask_blend_epi64(bmask, addv, subv);
    }
    return ge4_p1p1_to_p3(fe25_4x_carry(r));
}

GRACE_TGT_IFMA512
static void ge_scalarmult_base_ifma(uint8_t out[32], const uint8_t a[32]) {
    ed25519_ensure_ifma_tables();
    int8_t e[64];
    for (int i = 0; i < 32; i++) {
        e[2 * i]     = (int8_t)(a[i] & 15);
        e[2 * i + 1] = (int8_t)((a[i] >> 4) & 15);
    }
    int8_t carry = 0;
    for (int i = 0; i < 63; i++) {
        e[i] = (int8_t)(e[i] + carry);
        carry = (int8_t)((e[i] + 8) >> 4);
        e[i] = (int8_t)(e[i] - (carry << 4));
    }
    e[63] = (int8_t)(e[63] + carry);

    fe25_4x h;
    h.v[0] = _mm256_setr_epi64x(0, 1, 1, 0);
    for (int i = 1; i < 5; i++) h.v[i] = _mm256_setzero_si256();

    for (int i = 1; i < 64; i += 2) h = ge4_madd_signed_ct(h, i >> 1, e[i]);
    for (int d = 0; d < 4; d++) h = ge4_p1p1_to_p3(ge4_dbl_p1p1(h));
    for (int i = 0; i < 64; i += 2) h = ge4_madd_signed_ct(h, i >> 1, e[i]);

    ge_p3 p;
    for (int i = 0; i < 5; i++) {
        uint64_t lanes[4];
        _mm256_storeu_si256((__m256i *)lanes, h.v[i]);
        p.X[i] = lanes[0]; p.Y[i] = lanes[1]; p.Z[i] = lanes[2]; p.T[i] = lanes[3];
    }
    ge_p3_to_bytes(out, &p);
}

GRACE_TGT_IFMA512
static inline fe25_4x ge4_p3_to_cached(fe25_4x p) {
    /* [Y+X, Y-X, 2*Z, 2*d*T] */
    const __m256i p2_0 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFDAULL);
    const __m256i p2_1 = _mm256_set1_epi64x((long long)0xFFFFFFFFFFFFEULL);
    fe25_4x mul_rhs, P_prep;
    for (int i = 0; i < 5; i++) {
        __m256i px = _mm256_permute4x64_epi64(p.v[i], 0x00);
        __m256i py = _mm256_permute4x64_epi64(p.v[i], 0x55);
        __m256i ypx = _mm256_add_epi64(py, px);
        __m256i ymx = _mm256_sub_epi64(_mm256_add_epi64(py, i == 0 ? p2_0 : p2_1), px);
        __m256i p01 = _mm256_mask_blend_epi64(0x2u, ypx, ymx);
        P_prep.v[i] = _mm256_mask_blend_epi64(0xCu, p01, p.v[i]);
        mul_rhs.v[i] = _mm256_setr_epi64x(i == 0 ? 1LL : 0LL, i == 0 ? 1LL : 0LL, i == 0 ? 2LL : 0LL, (long long)ED_D2[i]);
    }
    return fe25_4x_mul(fe25_4x_carry(P_prep), mul_rhs);
}

GRACE_TGT_IFMA512
static void ge_double_scalarmult_vartime_ifma(uint8_t out[32], const uint8_t a[32], const ge_p3 *A, const uint8_t b[32]) {
    ed25519_ensure_ifma_tables();
    int8_t anaf[256], bnaf[256];
    ed_wnaf(anaf, a, 5);
    ed_wnaf(bnaf, b, 6);

    fe25_4x A4;
    for (int i = 0; i < 5; i++) {
        A4.v[i] = _mm256_setr_epi64x((long long)A->X[i], (long long)A->Y[i], (long long)A->Z[i], (long long)A->T[i]);
    }
    A4 = fe25_4x_carry(A4);

    fe25_4x Ai[8];
    Ai[0] = ge4_p3_to_cached(A4);
    fe25_4x A2 = ge4_p1p1_to_p3(ge4_dbl_p1p1(A4));
    fe25_4x A2c = ge4_p3_to_cached(A2);
    fe25_4x cur = A4;
    for (int j = 1; j < 8; j++) {
        cur = ge4_p1p1_to_p3(ge4_add_p1p1(cur, A2c, 0));
        Ai[j] = ge4_p3_to_cached(cur);
    }

    int top = 255;
    while (top >= 0 && anaf[top] == 0 && bnaf[top] == 0) top--;

    fe25_4x r;
    r.v[0] = _mm256_setr_epi64x(0, 1, 1, 0);
    for (int i = 1; i < 5; i++) r.v[i] = _mm256_setzero_si256();

    for (int i = top; i >= 0; i--) {
        r = ge4_p1p1_to_p3(ge4_dbl_p1p1(r));
        int8_t ai = anaf[i], bi = bnaf[i];
        if (ai != 0) {
            if (ai > 0) r = ge4_p1p1_to_p3(ge4_add_p1p1(r, Ai[(ai - 1) >> 1], 0));
            else        r = ge4_p1p1_to_p3(ge4_add_p1p1(r, Ai[(-ai - 1) >> 1], 1));
        }
        if (bi != 0) {
            if (bi > 0) r = ge4_p1p1_to_p3(ge4_add_p1p1(r, g_ed_bi_4x[(bi - 1) >> 1], 0));
            else        r = ge4_p1p1_to_p3(ge4_add_p1p1(r, g_ed_bi_4x[(-bi - 1) >> 1], 1));
        }
    }

    ge_p2 res;
    for (int i = 0; i < 5; i++) {
        uint64_t lanes[4];
        _mm256_storeu_si256((__m256i *)lanes, r.v[i]);
        res.X[i] = lanes[0]; res.Y[i] = lanes[1]; res.Z[i] = lanes[2];
    }
    ge_p2_to_bytes(out, &res);
}
#endif

#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
GRACE_TGT_IFMA512
static void x25519_base_ifma(fe25519 Y, fe25519 Z, const uint8_t k[32]) {
    ed25519_ensure_ifma_tables();
    int8_t e[64];
    for (int i = 0; i < 32; i++) {
        e[2 * i]     = (int8_t)(k[i] & 15);
        e[2 * i + 1] = (int8_t)((k[i] >> 4) & 15);
    }
    int8_t carry = 0;
    for (int i = 0; i < 63; i++) {
        e[i] = (int8_t)(e[i] + carry);
        carry = (int8_t)((e[i] + 8) >> 4);
        e[i] = (int8_t)(e[i] - (carry << 4));
    }
    e[63] = (int8_t)(e[63] + carry);
    fe25_4x h;
    h.v[0] = _mm256_setr_epi64x(0, 1, 1, 0);
    for (int i = 1; i < 5; i++) h.v[i] = _mm256_setzero_si256();
    for (int i = 1; i < 64; i += 2) h = ge4_madd_signed_ct(h, i >> 1, e[i]);
    for (int d = 0; d < 4; d++) h = ge4_p1p1_to_p3(ge4_dbl_p1p1(h));
    for (int i = 0; i < 64; i += 2) h = ge4_madd_signed_ct(h, i >> 1, e[i]);
    for (int i = 0; i < 5; i++) {
        uint64_t lanes[4];
        _mm256_storeu_si256((__m256i *)lanes, h.v[i]);
        Y[i] = lanes[1]; Z[i] = lanes[2];
    }
}
#endif

static void x25519_base_raw(uint8_t out[32], const uint8_t scalar[32]) {
    uint8_t k[32];
    memcpy(k, scalar, 32);
    k[0] &= 248u;
    k[31] = (uint8_t)((k[31] & 127u) | 64u);
    fe25519 Y, Z;
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (grace_has_avx512_ifma()) {
        x25519_base_ifma(Y, Z, k);
    } else
#endif
    {
        ge_p3 A;
        ge_scalarmult_base(&A, k);
        fe25_copy(Y, A.Y); fe25_copy(Z, A.Z);
    }
    fe25519 num, den, den_inv, u;
    fe25_add(num, Z, Y); fe25_carry(num);
    fe25_sub(den, Z, Y);
    fe25_inv(den_inv, den);
    fe25_mul(u, num, den_inv);
    fe25_to_bytes(out, u);
}

static const GraceEdSignCache *ed25519_expand_seed(const uint8_t seed[32]) {
    if (g_ed_sign_cache.valid) {
        volatile uint8_t diff = 0;
        for (int i = 0; i < 32; i++) diff |= (uint8_t)(g_ed_sign_cache.seed[i] ^ seed[i]);
        if (diff == 0) return &g_ed_sign_cache;
    }
    uint8_t h[64];
    grace_sha512_core(seed, 32, h, 0);
    memcpy(g_ed_sign_cache.seed, seed, 32);
    memcpy(g_ed_sign_cache.a, h, 32);
    g_ed_sign_cache.a[0] &= 248u;
    g_ed_sign_cache.a[31] = (uint8_t)((g_ed_sign_cache.a[31] & 63u) | 64u);
    memcpy(g_ed_sign_cache.prefix, h + 32, 32);
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (grace_has_avx512_ifma()) {
        ge_scalarmult_base_ifma(g_ed_sign_cache.pub, g_ed_sign_cache.a);
    } else
#endif
    {
        ge_p3 A;
        ge_scalarmult_base(&A, g_ed_sign_cache.a);
        ge_p3_to_bytes(g_ed_sign_cache.pub, &A);
    }
    g_ed_sign_cache.valid = 1;
    return &g_ed_sign_cache;
}

GraceBytes *grace_crypto_ed25519_public_key(GraceBytes *seed) {
    if (!seed || seed->len != 32) return grace_bytes_new();
    const GraceEdSignCache *ec = ed25519_expand_seed(seed->data);
    GraceBytes *out = grace_bytes_with_capacity(32);
    out->len = 32;
    memcpy(out->data, ec->pub, 32);
    return out;
}

GraceBytes *grace_crypto_ed25519_sign(GraceBytes *seed, GraceBytes *msg) {
    if (!seed || seed->len != 32) return grace_bytes_new();
    const uint8_t *mp = (msg && msg->data) ? msg->data : (const uint8_t *)"";
    size_t mlen = msg ? (size_t)msg->len : 0;
    const GraceEdSignCache *ec = ed25519_expand_seed(seed->data);

    /* r = SHA512(prefix || msg) mod L */
    uint8_t stack_buf[1152];
    uint8_t *buf = (64 + mlen <= sizeof(stack_buf)) ? stack_buf : (uint8_t *)malloc(64 + mlen);
    memcpy(buf, ec->prefix, 32);
    if (mlen > 0) memcpy(buf + 32, mp, mlen);
    uint8_t hram[64], r_sc[32];
    grace_sha512_core(buf, 32 + mlen, hram, 0);
    ed_sc_reduce64(r_sc, hram);

    /* R = r * B */
    uint8_t r_enc[32];
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (grace_has_avx512_ifma()) {
        ge_scalarmult_base_ifma(r_enc, r_sc);
    } else
#endif
    {
        ge_p3 R;
        ge_scalarmult_base(&R, r_sc);
        ge_p3_to_bytes(r_enc, &R);
    }

    /* k = SHA512(R || pub || msg) mod L */
    memcpy(buf, r_enc, 32);
    memcpy(buf + 32, ec->pub, 32);
    if (mlen > 0) memcpy(buf + 64, mp, mlen);
    grace_sha512_core(buf, 64 + mlen, hram, 0);
    if (buf != stack_buf) free(buf);
    uint8_t k_sc[32];
    ed_sc_reduce64(k_sc, hram);

    /* S = (k * a + r) mod L */
    GraceBytes *sig = grace_bytes_with_capacity(64);
    sig->len = 64;
    memcpy(sig->data, r_enc, 32);
    ed_sc_muladd(sig->data + 32, k_sc, ec->a, r_sc);
    return sig;
}

int64_t grace_crypto_ed25519_verify(GraceBytes *pubkey, GraceBytes *msg, GraceBytes *sig) {
    if (!pubkey || !sig || pubkey->len != 32 || sig->len != 64) return 0;
    const uint8_t *pk = pubkey->data;
    const uint8_t *r_enc = sig->data;
    const uint8_t *s_bytes = sig->data + 32;

    /* Reject non-canonical S >= L */
    uint64_t s0, s1, s2, s3;
    memcpy(&s0, s_bytes, 8); memcpy(&s1, s_bytes+8, 8);
    memcpy(&s2, s_bytes+16, 8); memcpy(&s3, s_bytes+24, 8);
    int s_lt_l = 0;
    if (s3 < 0x1000000000000000ULL) s_lt_l = 1;
    else if (s3 == 0x1000000000000000ULL && s2 == 0) {
        if (s1 < 0x14def9dea2f79cd6ULL) s_lt_l = 1;
        else if (s1 == 0x14def9dea2f79cd6ULL && s0 < 0x5812631a5cf5d3edULL) s_lt_l = 1;
    }
    if (!s_lt_l) return 0;

    ge_p3 negA;
    if (!ge_frombytes_negate_vartime(&negA, pk)) return 0;

    /* k = SHA512(R || pub || msg) mod L */
    const uint8_t *mp = (msg && msg->data) ? msg->data : (const uint8_t *)"";
    size_t mlen = msg ? (size_t)msg->len : 0;
    uint8_t stack_buf[1152];
    uint8_t *buf = (64 + mlen <= sizeof(stack_buf)) ? stack_buf : (uint8_t *)malloc(64 + mlen);
    memcpy(buf, r_enc, 32);
    memcpy(buf + 32, pk, 32);
    if (mlen > 0) memcpy(buf + 64, mp, mlen);
    uint8_t hram[64], k_sc[32];
    grace_sha512_core(buf, 64 + mlen, hram, 0);
    if (buf != stack_buf) free(buf);
    ed_sc_reduce64(k_sc, hram);

    uint8_t r_check[32];
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (grace_has_avx512_ifma()) {
        ge_double_scalarmult_vartime_ifma(r_check, k_sc, &negA, s_bytes);
    } else
#endif
    {
        ge_p2 R;
        ge_double_scalarmult_vartime(&R, k_sc, &negA, s_bytes);
        ge_p2_to_bytes(r_check, &R);
    }
    volatile uint8_t diff = 0;
    for (int i = 0; i < 32; i++) diff |= (uint8_t)(r_check[i] ^ r_enc[i]);
    return diff == 0 ? 1 : 0;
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
