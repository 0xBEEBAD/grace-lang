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

/* ---------- SOTA Hybrid IPS4o L2-Buffered In-Place MSD + L2-Hot Multi-Pass LSD Radix Sort ---------- */

/* L2-resident multi-pass LSD radix sort for sub-buckets <= 65536 elements (<= 512 KiB).
 * Computes all active byte histograms in a single pass, then ping-pongs sequentially in L2 cache. */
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

/* IPS4o-style 256-bucket L2-buffered in-place block classification & permutation.
 * Eliminates serial element-level pointer chasing across L3/DRAM while bounding scratch <= 512 KiB. */
static void ips4o_msd_radix(int64_t *a, int64_t n, int shift, int64_t *scratch) {
    if (n <= 48 || shift < 0) {
        pdq_insertion_sort(a, a + n);
        return;
    }
    if (n <= 65536) {
        lsd_radix_small(a, n, shift, scratch);
        return;
    }

    const uint64_t sign_flip = (shift == 56) ? 0x8000000000000000ULL : 0ULL;
    const size_t nb = (size_t)n >> 6; /* 64 elements = 512B per block */
    const size_t rem = (size_t)n & 63u;
    int64_t tail[64];
    if (rem > 0) memcpy(tail, a + (nb << 6), rem * sizeof(int64_t));

    /* Reuse first 128 KiB of the 512 KiB scratch buffer as buf[256][64] */
    int64_t (*buf)[64] = (int64_t (*)[64])scratch;
    uint8_t *block_owner = (uint8_t *)malloc(nb ? nb : 1);
    if (!block_owner) grace_trap("oom", "failed to allocate radix block metadata");

    uint8_t bcnt[256];
    uint32_t out_blk_cnt[256];
    memset(bcnt, 0, sizeof(bcnt));
    memset(out_blk_cnt, 0, sizeof(out_blk_cnt));
    size_t wblk = 0;

    /* Phase 1: Single sequential pass classifies all elements into homogeneous 512B blocks */
    int64_t rtmp[64];
    for (size_t rblk = 0; rblk < nb; rblk++) {
        memcpy(rtmp, a + (rblk << 6), 64 * sizeof(int64_t));
        for (int j = 0; j < 64; j++) {
            int64_t x = rtmp[j];
            uint8_t d = (uint8_t)((((uint64_t)x ^ sign_flip) >> shift) & 0xFFu);
            uint8_t c = bcnt[d];
            buf[d][c++] = x;
            if (__builtin_expect(c == 64, 0)) {
                memcpy(a + (wblk << 6), buf[d], 64 * sizeof(int64_t));
                block_owner[wblk++] = d;
                out_blk_cnt[d]++;
                c = 0;
            }
            bcnt[d] = c;
        }
    }
    for (size_t j = 0; j < rem; j++) {
        int64_t x = tail[j];
        uint8_t d = (uint8_t)((((uint64_t)x ^ sign_flip) >> shift) & 0xFFu);
        uint8_t c = bcnt[d];
        buf[d][c++] = x;
        if (__builtin_expect(c == 64, 0)) {
            memcpy(a + (wblk << 6), buf[d], 64 * sizeof(int64_t));
            block_owner[wblk++] = d;
            out_blk_cnt[d]++;
            c = 0;
        }
        bcnt[d] = c;
    }

    /* Phase 2: In-place block cycle permutation (64x fewer moves, 512B AVX2 copies!) */
    size_t blk_start[256], blk_end[256], blk_cur[256];
    size_t boff = 0;
    for (int d = 0; d < 256; d++) {
        blk_start[d] = boff;
        blk_cur[d] = boff;
        boff += out_blk_cnt[d];
        blk_end[d] = boff;
    }
    int64_t blk_a[64], blk_b[64];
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
            memcpy(cur_p, a + (pos << 6), 64 * sizeof(int64_t));
            do {
                size_t target = blk_cur[dst]++;
                uint8_t next_dst = block_owner[target];
                memcpy(nxt_p, a + (target << 6), 64 * sizeof(int64_t));
                memcpy(a + (target << 6), cur_p, 64 * sizeof(int64_t));
                block_owner[target] = dst;
                int64_t *sw = cur_p; cur_p = nxt_p; nxt_p = sw;
                dst = next_dst;
            } while (dst != (uint8_t)d);
            memcpy(a + (pos << 6), cur_p, 64 * sizeof(int64_t));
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
        final_cnt[d] = ((size_t)out_blk_cnt[d] << 6) + (size_t)bcnt[d];
        foff += final_cnt[d];
    }
    for (int d = 255; d >= 0; d--) {
        size_t full = (size_t)out_blk_cnt[d] << 6;
        size_t src_off = blk_start[d] << 6;
        if (full > 0 && final_start[d] != src_off) {
            memmove(a + final_start[d], a + src_off, full * sizeof(int64_t));
        }
        if (bcnt[d] > 0) {
            memcpy(a + final_start[d] + full, buf[d], (size_t)bcnt[d] * sizeof(int64_t));
        }
    }

    /* Phase 4: Sort each sub-bucket (<= 65536 runs L2-hot multi-pass LSD!) */
    if (shift > 0) {
        for (int d = 0; d < 256; d++) {
            size_t sz = final_cnt[d];
            if (sz <= 1) continue;
            if (sz <= 48) pdq_insertion_sort(a + final_start[d], a + final_start[d] + sz);
            else if (sz <= 65536) lsd_radix_small(a + final_start[d], (int64_t)sz, shift - 8, scratch);
            else ips4o_msd_radix(a + final_start[d], (int64_t)sz, shift - 8, scratch);
        }
    }
}

void grace_sort_i64_asc(GraceVec *v) {
    if (!v || v->len <= 1) return;
    if (v->len <= 256) {
        int depth = 64 - __builtin_clzll((uint64_t)v->len);
        pdq_loop(v->data, v->data + v->len, depth, 1);
        return;
    }
    /* Single O(n) pre-scan: detects already-sorted input AND skips constant high bytes! */
    int64_t *a = v->data;
    int64_t n = v->len;
    uint64_t u0 = (uint64_t)a[0] ^ 0x8000000000000000ULL;
    uint64_t diff_or = 0;
    int sorted = 1;
    for (int64_t i = 1; i < n; i++) {
        if (a[i - 1] > a[i]) sorted = 0;
        diff_or |= (((uint64_t)a[i] ^ 0x8000000000000000ULL) ^ u0);
    }
    if (sorted || diff_or == 0) return;
    int top_bit = 63 - __builtin_clzll(diff_or);
    int start_shift = top_bit & ~7;
    size_t sc_elems = (size_t)(n < 65536 ? n : 65536);
    if (sc_elems < 16384) sc_elems = 16384; /* >= 128 KiB for buf[256][64] */
    int64_t *scratch = (int64_t *)malloc(sc_elems * sizeof(int64_t));
    if (!scratch) grace_trap("oom", "failed to allocate sort scratch buffer");
    if (n <= 65536) lsd_radix_small(a, n, start_shift, scratch);
    else ips4o_msd_radix(a, n, start_shift, scratch);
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

/* ---------- SHA-256 (Runtime SHA-NI Hardware Acceleration + Portable Scalar) ---------- */

static const uint32_t SHA256_K[64] = {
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

        #define SHANI_STEP(m0, m1, m2, m3, k0, k1, k2, k3, sched) do { \
            __m128i msg = _mm_add_epi32(m0, _mm_set_epi32((int)(k3), (int)(k2), (int)(k1), (int)(k0))); \
            state1 = _mm_sha256rnds2_epu32(state1, state0, msg); \
            msg = _mm_shuffle_epi32(msg, 0x0E); \
            state0 = _mm_sha256rnds2_epu32(state0, state1, msg); \
            if (sched) { \
                m0 = _mm_sha256msg1_epu32(m0, m1); \
                __m128i mt = _mm_alignr_epi8(m3, m2, 4); \
                m0 = _mm_add_epi32(m0, mt); \
                m0 = _mm_sha256msg2_epu32(m0, m3); \
            } \
        } while (0)

        /* Rounds 0..47 with message schedule updates */
        SHANI_STEP(msg0, msg1, msg2, msg3, SHA256_K[0],  SHA256_K[1],  SHA256_K[2],  SHA256_K[3],  1);
        SHANI_STEP(msg1, msg2, msg3, msg0, SHA256_K[4],  SHA256_K[5],  SHA256_K[6],  SHA256_K[7],  1);
        SHANI_STEP(msg2, msg3, msg0, msg1, SHA256_K[8],  SHA256_K[9],  SHA256_K[10], SHA256_K[11], 1);
        SHANI_STEP(msg3, msg0, msg1, msg2, SHA256_K[12], SHA256_K[13], SHA256_K[14], SHA256_K[15], 1);
        SHANI_STEP(msg0, msg1, msg2, msg3, SHA256_K[16], SHA256_K[17], SHA256_K[18], SHA256_K[19], 1);
        SHANI_STEP(msg1, msg2, msg3, msg0, SHA256_K[20], SHA256_K[21], SHA256_K[22], SHA256_K[23], 1);
        SHANI_STEP(msg2, msg3, msg0, msg1, SHA256_K[24], SHA256_K[25], SHA256_K[26], SHA256_K[27], 1);
        SHANI_STEP(msg3, msg0, msg1, msg2, SHA256_K[28], SHA256_K[29], SHA256_K[30], SHA256_K[31], 1);
        SHANI_STEP(msg0, msg1, msg2, msg3, SHA256_K[32], SHA256_K[33], SHA256_K[34], SHA256_K[35], 1);
        SHANI_STEP(msg1, msg2, msg3, msg0, SHA256_K[36], SHA256_K[37], SHA256_K[38], SHA256_K[39], 1);
        SHANI_STEP(msg2, msg3, msg0, msg1, SHA256_K[40], SHA256_K[41], SHA256_K[42], SHA256_K[43], 1);
        SHANI_STEP(msg3, msg0, msg1, msg2, SHA256_K[44], SHA256_K[45], SHA256_K[46], SHA256_K[47], 1);
        /* Final rounds 48..63 */
        SHANI_STEP(msg0, msg1, msg2, msg3, SHA256_K[48], SHA256_K[49], SHA256_K[50], SHA256_K[51], 0);
        SHANI_STEP(msg1, msg2, msg3, msg0, SHA256_K[52], SHA256_K[53], SHA256_K[54], SHA256_K[55], 0);
        SHANI_STEP(msg2, msg3, msg0, msg1, SHA256_K[56], SHA256_K[57], SHA256_K[58], SHA256_K[59], 0);
        SHANI_STEP(msg3, msg0, msg1, msg2, SHA256_K[60], SHA256_K[61], SHA256_K[62], SHA256_K[63], 0);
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
    static int cached = -1;
    if (cached >= 0) return cached;
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    int ok = 0;
    if (__get_cpuid(1, &eax, &ebx, &ecx, &edx) && (ecx & (1u << 19))) {
        if (__get_cpuid_count(7, 0, &eax, &ebx, &ecx, &edx) && (ebx & (1u << 29))) {
            ok = 1;
        }
    }
    cached = ok;
    return ok;
}
#endif

static void grace_sha256_digest(const uint8_t *data, size_t len, uint8_t out[32]) {
    uint32_t state[8] = {
        0x6a09e667u, 0xbb67ae85u, 0x3c6ef372u, 0xa54ff53au,
        0x510e527fu, 0x9b05688cu, 0x1f83d9abu, 0x5be0cd19u
    };
#if defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
    int use_shani = grace_has_shani();
#elif defined(__x86_64__)
    int use_shani = 0;
#endif
    size_t full_blocks = len >> 6;
    if (full_blocks > 0) {
#if defined(__x86_64__)
        if (use_shani) sha256_compress_shani(state, data, full_blocks);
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
#if defined(__x86_64__)
    if (use_shani) sha256_compress_shani(state, tail, tblocks);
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

static char *grace_b64_encode_raw(const uint8_t *in, size_t len, const char *tbl, int pad) {
    size_t cap = ((len + 2) / 3) * 4 + 1;
    char *out = (char *)malloc(cap);
    if (!out) grace_trap("oom", "failed to allocate Base64 output");
    grace_hint_hugepage(out, cap);
    size_t i = 0, o = 0;
#if defined(__AVX2__)
    /* Muła & Lemire AVX2 24->32 byte Base64 encoder (~15-20 GB/s!) */
    if (len >= 32) {
        int is_url = (tbl[62] == '-');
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
#if defined(__AVX2__)
    /* Muła & Lemire AVX2 32->24 byte Base64 decoder (~15 GB/s!) */
    if (n >= 36) {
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
        /* Keep last >=4 bytes for '=' padding handling */
        while (i + 36 <= n) {
            __m256i v = _mm256_loadu_si256((const __m256i *)(s + i));
            __m256i lo = _mm256_and_si256(v, mask_0f);
            __m256i hi = _mm256_and_si256(_mm256_srli_epi32(v, 4), mask_0f);
            __m256i valid = _mm256_and_si256(_mm256_shuffle_epi8(lo_lut, lo), _mm256_shuffle_epi8(hi_lut, hi));
            if (__builtin_expect(_mm256_movemask_epi8(_mm256_cmpeq_epi8(valid, v_zero)) != 0, 0)) {
                break; /* fallback to scalar (e.g. URL-safe or invalid) */
            }
            __m256i eq2f = _mm256_cmpeq_epi8(v, v_slash);
            __m256i idx = _mm256_add_epi8(v, _mm256_shuffle_epi8(roll_lut, hi));
            idx = _mm256_add_epi8(idx, _mm256_and_si256(eq2f, v_neg3));
            __m256i merged = _mm256_maddubs_epi16(idx, mul_64_1);
            merged = _mm256_madd_epi16(merged, mul_4096);
            __m256i packed = _mm256_shuffle_epi8(merged, pack_shuf);
            _mm_storeu_si128((__m128i *)(out->data + out->len), _mm256_castsi256_si128(packed));
            _mm_storeu_si128((__m128i *)(out->data + out->len + 12), _mm256_extracti128_si256(packed, 1));
            i += 32;
            out->len += 24;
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
