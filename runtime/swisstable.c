/* ---------- Fast Hashing: WyHash, Hardware SSE4.2 CRC-32C, SipHash-1-3, FNV-1a ---------- */

static inline uint64_t grace_wymum(uint64_t a, uint64_t b) {
    __uint128_t r = (__uint128_t)a * (__uint128_t)b;
    return (uint64_t)r ^ (uint64_t)(r >> 64);
}

static inline uint64_t grace_read8_le(const uint8_t *p) {
    uint64_t v;
    memcpy(&v, p, 8);
    return v;
}

static inline uint64_t grace_read4_le(const uint8_t *p) {
    uint32_t v;
    memcpy(&v, p, 4);
    return (uint64_t)v;
}

static uint64_t grace_wyhash_raw(const uint8_t *p, size_t len, uint64_t seed) {
    static const uint64_t s0 = 0xa0761d6478bd642fULL;
    static const uint64_t s1 = 0xe7037ed1a0b428dbULL;
    static const uint64_t s2 = 0x8ebc6af09c88c6e3ULL;
    static const uint64_t s3 = 0x589965cc75374cc3ULL;
    seed ^= grace_wymum(seed ^ s0, s1);
    uint64_t a, b;
    if (__builtin_expect(len <= 16, 1)) {
        if (len >= 4) {
            a = (grace_read4_le(p) << 32) | grace_read4_le(p + ((len >> 3) << 2));
            b = (grace_read4_le(p + len - 4) << 32) | grace_read4_le(p + len - 4 - ((len >> 3) << 2));
        } else if (len > 0) {
            a = ((uint64_t)p[0] << 16) | ((uint64_t)p[len >> 1] << 8) | p[len - 1];
            b = 0;
        } else {
            a = b = 0;
        }
    } else {
        size_t i = len;
        if (i > 48) {
            uint64_t see1 = seed, see2 = seed;
            do {
                seed = grace_wymum(grace_read8_le(p) ^ s1, grace_read8_le(p + 8) ^ seed);
                see1 = grace_wymum(grace_read8_le(p + 16) ^ s2, grace_read8_le(p + 24) ^ see1);
                see2 = grace_wymum(grace_read8_le(p + 32) ^ s3, grace_read8_le(p + 40) ^ see2);
                p += 48;
                i -= 48;
            } while (__builtin_expect(i > 48, 1));
            seed ^= see1 ^ see2;
        }
        while (i > 16) {
            seed = grace_wymum(grace_read8_le(p) ^ s1, grace_read8_le(p + 8) ^ seed);
            i -= 16;
            p += 16;
        }
        a = grace_read8_le(p + i - 16);
        b = grace_read8_le(p + i - 8);
    }
    return grace_wymum(s1 ^ (uint64_t)len, grace_wymum(a ^ s1, b ^ seed));
}

int64_t grace_hash_wyhash_u64(int64_t x, int64_t seed) {
    return (int64_t)grace_wymum((uint64_t)x ^ 0xa0761d6478bd642fULL, (uint64_t)seed ^ 0xe7037ed1a0b428dbULL);
}

int64_t grace_hash_wyhash_bytes(GraceBytes *b, int64_t seed) {
    if (!b || b->len <= 0) return (int64_t)grace_wyhash_raw((const uint8_t *)"", 0, (uint64_t)seed);
    return (int64_t)grace_wyhash_raw(b->data, (size_t)b->len, (uint64_t)seed);
}

int64_t grace_hash_wyhash_str(const char *s, int64_t seed) {
    if (!s) return (int64_t)grace_wyhash_raw((const uint8_t *)"", 0, (uint64_t)seed);
    return (int64_t)grace_wyhash_raw((const uint8_t *)s, strlen(s), (uint64_t)seed);
}

/* ---------- 4-Way Parallel Hardware CRC-32C (x86_64 SSE4.2 + ARM64 +crc) + LUT Fallback ---------- */

#define GRACE_CRC32C_POLY 0x82F63B78u
#define GRACE_CRC32C_BLK  1024u

static _Atomic int g_crc32c_init_state = 0; /* 0=uninit, 1=initing, 2=ready */
static uint32_t g_crc32c_tab[256];
static uint32_t g_crc32c_m1k[4][256];
static uint32_t g_crc32c_m2k[4][256];
static uint32_t g_crc32c_m3k[4][256];

static uint32_t crc32c_gf2_mul_bits(const uint32_t mat[32], uint32_t vec) {
    uint32_t sum = 0;
    const uint32_t *m = mat;
    while (vec) {
        if (vec & 1u) sum ^= *m;
        vec >>= 1;
        m++;
    }
    return sum;
}

static void crc32c_gf2_sq(uint32_t dst[32], const uint32_t src[32]) {
    for (int n = 0; n < 32; n++) dst[n] = crc32c_gf2_mul_bits(src, src[n]);
}

static void crc32c_build_byte_lut(uint32_t lut[4][256], const uint32_t mat[32]) {
    for (int b = 0; b < 4; b++) {
        uint32_t sh = (uint32_t)(b * 8);
        for (uint32_t v = 0; v < 256; v++) {
            lut[b][v] = crc32c_gf2_mul_bits(mat, v << sh);
        }
    }
}

__attribute__((noinline, cold))
static void grace_crc32c_init_tables(void) {
    int expected = 0;
    if (atomic_compare_exchange_strong_explicit(&g_crc32c_init_state, &expected, 1,
            memory_order_acq_rel, memory_order_acquire)) {
        for (uint32_t i = 0; i < 256; i++) {
            uint32_t c = i;
            for (int b = 0; b < 8; b++) {
                c = (c >> 1) ^ (GRACE_CRC32C_POLY & (0u - (c & 1u)));
            }
            g_crc32c_tab[i] = c;
        }
        uint32_t odd[32], even[32], m1k[32], m2k[32], m3k[32];
        odd[0] = GRACE_CRC32C_POLY;
        for (int i = 1; i < 32; i++) odd[i] = 1u << (i - 1);
        crc32c_gf2_sq(even, odd); /* 2 bits */
        crc32c_gf2_sq(odd, even); /* 4 bits */
        crc32c_gf2_sq(even, odd); /* 8 bits = 1 byte */
        /* Square 10 times: 1 -> 2 -> 4 -> 8 -> 16 -> 32 -> 64 -> 128 -> 256 -> 512 -> 1024 bytes */
        for (int k = 0; k < 5; k++) {
            crc32c_gf2_sq(odd, even);
            crc32c_gf2_sq(even, odd);
        }
        memcpy(m1k, even, sizeof(m1k));
        crc32c_gf2_sq(m2k, m1k);
        for (int i = 0; i < 32; i++) m3k[i] = crc32c_gf2_mul_bits(m2k, m1k[i]);
        crc32c_build_byte_lut(g_crc32c_m1k, m1k);
        crc32c_build_byte_lut(g_crc32c_m2k, m2k);
        crc32c_build_byte_lut(g_crc32c_m3k, m3k);
        atomic_store_explicit(&g_crc32c_init_state, 2, memory_order_release);
    } else {
        while (atomic_load_explicit(&g_crc32c_init_state, memory_order_acquire) != 2) {}
    }
}

static inline void grace_crc32c_ensure_tables(void) {
    if (__builtin_expect(atomic_load_explicit(&g_crc32c_init_state, memory_order_acquire) != 2, 0)) {
        grace_crc32c_init_tables();
    }
}

static inline uint32_t crc32c_shift_lut(const uint32_t lut[4][256], uint32_t v) {
    return lut[0][v & 0xFFu] ^ lut[1][(v >> 8) & 0xFFu] ^
           lut[2][(v >> 16) & 0xFFu] ^ lut[3][v >> 24];
}

#if defined(__x86_64__) || defined(_M_X64)
#if defined(__GNUC__) || defined(__clang__)
static inline int grace_has_sse42(void) {
#if defined(__SSE4_2__)
    return 1;
#else
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    int ok = (__get_cpuid(1, &eax, &ebx, &ecx, &edx) && (ecx & (1u << 20))) ? 1 : 0;
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
#endif
}

__attribute__((target("sse4.2,crc32")))
static uint32_t grace_crc32c_sse42(const uint8_t *p, size_t len) {
    uint64_t crc = 0xFFFFFFFFULL;
    size_t i = 0;
    if (len >= GRACE_CRC32C_BLK * 4u) {
        grace_crc32c_ensure_tables();
        while (i + GRACE_CRC32C_BLK * 4u <= len) {
            const uint8_t *p0 = p + i;
            const uint8_t *p1 = p0 + GRACE_CRC32C_BLK;
            const uint8_t *p2 = p1 + GRACE_CRC32C_BLK;
            const uint8_t *p3 = p2 + GRACE_CRC32C_BLK;
            uint64_t c0 = crc, c1 = 0, c2 = 0, c3 = 0;
            for (size_t j = 0; j < GRACE_CRC32C_BLK; j += 32) {
                c0 = _mm_crc32_u64(c0, grace_read8_le(p0 + j));
                c1 = _mm_crc32_u64(c1, grace_read8_le(p1 + j));
                c2 = _mm_crc32_u64(c2, grace_read8_le(p2 + j));
                c3 = _mm_crc32_u64(c3, grace_read8_le(p3 + j));

                c0 = _mm_crc32_u64(c0, grace_read8_le(p0 + j + 8));
                c1 = _mm_crc32_u64(c1, grace_read8_le(p1 + j + 8));
                c2 = _mm_crc32_u64(c2, grace_read8_le(p2 + j + 8));
                c3 = _mm_crc32_u64(c3, grace_read8_le(p3 + j + 8));

                c0 = _mm_crc32_u64(c0, grace_read8_le(p0 + j + 16));
                c1 = _mm_crc32_u64(c1, grace_read8_le(p1 + j + 16));
                c2 = _mm_crc32_u64(c2, grace_read8_le(p2 + j + 16));
                c3 = _mm_crc32_u64(c3, grace_read8_le(p3 + j + 16));

                c0 = _mm_crc32_u64(c0, grace_read8_le(p0 + j + 24));
                c1 = _mm_crc32_u64(c1, grace_read8_le(p1 + j + 24));
                c2 = _mm_crc32_u64(c2, grace_read8_le(p2 + j + 24));
                c3 = _mm_crc32_u64(c3, grace_read8_le(p3 + j + 24));
            }
            crc = (uint64_t)(crc32c_shift_lut(g_crc32c_m3k, (uint32_t)c0) ^
                             crc32c_shift_lut(g_crc32c_m2k, (uint32_t)c1) ^
                             crc32c_shift_lut(g_crc32c_m1k, (uint32_t)c2) ^
                             (uint32_t)c3);
            i += GRACE_CRC32C_BLK * 4u;
        }
    }
    for (; i + 8 <= len; i += 8) {
        crc = _mm_crc32_u64(crc, grace_read8_le(p + i));
    }
    for (; i < len; i++) {
        crc = _mm_crc32_u8((uint32_t)crc, p[i]);
    }
    return (uint32_t)(crc ^ 0xFFFFFFFFULL);
}
#endif
#elif defined(__aarch64__) || defined(_M_ARM64)
static inline int grace_has_arm_crc32(void) {
#if defined(__ARM_FEATURE_CRC32)
    return 1;
#elif defined(__APPLE__)
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    int val = 0;
    size_t sz = sizeof(val);
    int ok = (sysctlbyname("hw.optional.armv8_crc32", &val, &sz, NULL, 0) == 0 && val != 0) ? 1 : 0;
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
#elif defined(__linux__)
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    unsigned long hwcap = getauxval(16 /* AT_HWCAP */);
    int ok = (hwcap & (1UL << 7 /* HWCAP_CRC32 */)) ? 1 : 0;
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
#elif defined(_WIN32)
    static _Atomic int cached = -1;
    int v = atomic_load_explicit(&cached, memory_order_relaxed);
    if (v >= 0) return v;
    int ok = IsProcessorFeaturePresent(31 /* PF_ARM_V8_CRC32_INSTRUCTIONS_AVAILABLE */) ? 1 : 0;
    atomic_store_explicit(&cached, ok, memory_order_relaxed);
    return ok;
#else
    return 0;
#endif
}

#if defined(__GNUC__) || defined(__clang__)
__attribute__((target("crc")))
static uint32_t grace_crc32c_arm64(const uint8_t *p, size_t len) {
    uint32_t crc = 0xFFFFFFFFu;
    size_t i = 0;
    if (len >= GRACE_CRC32C_BLK * 4u) {
        grace_crc32c_ensure_tables();
        while (i + GRACE_CRC32C_BLK * 4u <= len) {
            const uint8_t *p0 = p + i;
            const uint8_t *p1 = p0 + GRACE_CRC32C_BLK;
            const uint8_t *p2 = p1 + GRACE_CRC32C_BLK;
            const uint8_t *p3 = p2 + GRACE_CRC32C_BLK;
            uint32_t c0 = crc, c1 = 0, c2 = 0, c3 = 0;
            for (size_t j = 0; j < GRACE_CRC32C_BLK; j += 32) {
                c0 = __crc32cd(c0, grace_read8_le(p0 + j));
                c1 = __crc32cd(c1, grace_read8_le(p1 + j));
                c2 = __crc32cd(c2, grace_read8_le(p2 + j));
                c3 = __crc32cd(c3, grace_read8_le(p3 + j));

                c0 = __crc32cd(c0, grace_read8_le(p0 + j + 8));
                c1 = __crc32cd(c1, grace_read8_le(p1 + j + 8));
                c2 = __crc32cd(c2, grace_read8_le(p2 + j + 8));
                c3 = __crc32cd(c3, grace_read8_le(p3 + j + 8));

                c0 = __crc32cd(c0, grace_read8_le(p0 + j + 16));
                c1 = __crc32cd(c1, grace_read8_le(p1 + j + 16));
                c2 = __crc32cd(c2, grace_read8_le(p2 + j + 16));
                c3 = __crc32cd(c3, grace_read8_le(p3 + j + 16));

                c0 = __crc32cd(c0, grace_read8_le(p0 + j + 24));
                c1 = __crc32cd(c1, grace_read8_le(p1 + j + 24));
                c2 = __crc32cd(c2, grace_read8_le(p2 + j + 24));
                c3 = __crc32cd(c3, grace_read8_le(p3 + j + 24));
            }
            crc = crc32c_shift_lut(g_crc32c_m3k, c0) ^
                  crc32c_shift_lut(g_crc32c_m2k, c1) ^
                  crc32c_shift_lut(g_crc32c_m1k, c2) ^
                  c3;
            i += GRACE_CRC32C_BLK * 4u;
        }
    }
    for (; i + 8 <= len; i += 8) {
        crc = __crc32cd(crc, grace_read8_le(p + i));
    }
    for (; i < len; i++) {
        crc = __crc32cb(crc, p[i]);
    }
    return crc ^ 0xFFFFFFFFu;
}
#endif
#endif

static uint32_t grace_crc32c_raw(const uint8_t *p, size_t len) {
#if (defined(__x86_64__) || defined(_M_X64)) && (defined(__GNUC__) || defined(__clang__))
    if (__builtin_expect(grace_has_sse42(), 1)) return grace_crc32c_sse42(p, len);
#elif (defined(__aarch64__) || defined(_M_ARM64)) && (defined(__GNUC__) || defined(__clang__))
    if (__builtin_expect(grace_has_arm_crc32(), 1)) return grace_crc32c_arm64(p, len);
#endif
    grace_crc32c_ensure_tables();
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < len; i++) {
        crc = (crc >> 8) ^ g_crc32c_tab[(crc ^ p[i]) & 0xFFu];
    }
    return crc ^ 0xFFFFFFFFu;
}

int64_t grace_hash_crc32c_bytes(GraceBytes *b) {
    if (!b || b->len <= 0) return 0;
    return (int64_t)grace_crc32c_raw(b->data, (size_t)b->len);
}

int64_t grace_hash_crc32c_str(const char *s) {
    if (!s) return 0;
    return (int64_t)grace_crc32c_raw((const uint8_t *)s, strlen(s));
}

#define SIP_ROTL(x, b) (((x) << (b)) | ((x) >> (64 - (b))))
#define SIP_ROUND(v0, v1, v2, v3) do { \
    v0 += v1; v1 = SIP_ROTL(v1, 13); v1 ^= v0; v0 = SIP_ROTL(v0, 32); \
    v2 += v3; v3 = SIP_ROTL(v3, 16); v3 ^= v2; \
    v0 += v3; v3 = SIP_ROTL(v3, 21); v3 ^= v0; \
    v2 += v1; v1 = SIP_ROTL(v1, 17); v1 ^= v2; v2 = SIP_ROTL(v2, 32); \
} while (0)

static uint64_t grace_siphash13_raw(const uint8_t *in, size_t len, uint64_t k0, uint64_t k1) {
    uint64_t v0 = 0x736f6d6570736575ULL ^ k0;
    uint64_t v1 = 0x646f72616e646f6dULL ^ k1;
    uint64_t v2 = 0x6c7967656e657261ULL ^ k0;
    uint64_t v3 = 0x7465646279746573ULL ^ k1;
    const uint8_t *end = in + (len & ~(size_t)7);
    for (; in != end; in += 8) {
        uint64_t m = grace_read8_le(in);
        v3 ^= m;
        SIP_ROUND(v0, v1, v2, v3);
        v0 ^= m;
    }
    uint64_t b = ((uint64_t)len) << 56;
    switch (len & 7) {
        case 7: b |= ((uint64_t)in[6]) << 48; /* fallthrough */
        case 6: b |= ((uint64_t)in[5]) << 40; /* fallthrough */
        case 5: b |= ((uint64_t)in[4]) << 32; /* fallthrough */
        case 4: b |= ((uint64_t)in[3]) << 24; /* fallthrough */
        case 3: b |= ((uint64_t)in[2]) << 16; /* fallthrough */
        case 2: b |= ((uint64_t)in[1]) << 8;  /* fallthrough */
        case 1: b |= ((uint64_t)in[0]); break;
        default: break;
    }
    v3 ^= b;
    SIP_ROUND(v0, v1, v2, v3);
    v0 ^= b;
    v2 ^= 0xff;
    SIP_ROUND(v0, v1, v2, v3);
    SIP_ROUND(v0, v1, v2, v3);
    SIP_ROUND(v0, v1, v2, v3);
    return v0 ^ v1 ^ v2 ^ v3;
}

static inline uint64_t grace_siphash13_u64(uint64_t x, uint64_t k0, uint64_t k1) {
    uint64_t v0 = 0x736f6d6570736575ULL ^ k0;
    uint64_t v1 = 0x646f72616e646f6dULL ^ k1;
    uint64_t v2 = 0x6c7967656e657261ULL ^ k0;
    uint64_t v3 = 0x7465646279746573ULL ^ k1;
    v3 ^= x; SIP_ROUND(v0, v1, v2, v3); v0 ^= x;
    uint64_t b = 8ULL << 56;
    v3 ^= b; SIP_ROUND(v0, v1, v2, v3); v0 ^= b;
    v2 ^= 0xff;
    SIP_ROUND(v0, v1, v2, v3);
    SIP_ROUND(v0, v1, v2, v3);
    SIP_ROUND(v0, v1, v2, v3);
    return v0 ^ v1 ^ v2 ^ v3;
}

int64_t grace_hash_siphash13_bytes(GraceBytes *b, int64_t k0, int64_t k1) {
    if (!b || b->len <= 0) return (int64_t)grace_siphash13_raw((const uint8_t *)"", 0, (uint64_t)k0, (uint64_t)k1);
    return (int64_t)grace_siphash13_raw(b->data, (size_t)b->len, (uint64_t)k0, (uint64_t)k1);
}

int64_t grace_hash_fnv1a_bytes(GraceBytes *b) {
    uint64_t h = 14695981039346656037ULL;
    if (b && b->data) {
        for (int64_t i = 0; i < b->len; i++) {
            h ^= b->data[i];
            h *= 1099511628211ULL;
        }
    }
    return (int64_t)h;
}

/* ---------- 16-Way Portable SIMD SwissTable (x86_64 SSE2 + ARM64 NEON) + Lemire fastrange ---------- */

#define SWISS_EMPTY   0x80u
#define SWISS_DELETED 0xFEu
#define SWISS_GROUP   16u

#if defined(__SSE2__)
typedef __m128i swiss_group_t;
typedef uint32_t swiss_mask_t;

static inline swiss_group_t swiss_group_load(const uint8_t *ctrl_group) {
    return _mm_loadu_si128((const __m128i *)ctrl_group);
}
static inline swiss_mask_t swiss_group_match_byte(swiss_group_t grp, uint8_t tag) {
    return (uint32_t)_mm_movemask_epi8(_mm_cmpeq_epi8(grp, _mm_set1_epi8((char)tag)));
}
static inline swiss_mask_t swiss_group_match_empty_or_deleted(swiss_group_t grp) {
    return (uint32_t)_mm_movemask_epi8(grp);
}
static inline size_t swiss_mask_ctz(swiss_mask_t m) {
    return (size_t)__builtin_ctz(m);
}
#elif defined(__aarch64__) || defined(__ARM_NEON)
typedef uint8x16_t swiss_group_t;
typedef uint64_t swiss_mask_t;

static inline swiss_group_t swiss_group_load(const uint8_t *ctrl_group) {
    return vld1q_u8(ctrl_group);
}
static inline swiss_mask_t swiss_group_match_byte(swiss_group_t grp, uint8_t tag) {
    uint8x16_t cmp = vceqq_u8(grp, vdupq_n_u8(tag));
    uint8x8_t nib = vshrn_n_u16(vreinterpretq_u16_u8(cmp), 4);
    return vget_lane_u64(vreinterpret_u64_u8(nib), 0) & 0x1111111111111111ULL;
}
static inline swiss_mask_t swiss_group_match_empty_or_deleted(swiss_group_t grp) {
    uint8x16_t cmp = vreinterpretq_u8_s8(vcltzq_s8(vreinterpretq_s8_u8(grp)));
    uint8x8_t nib = vshrn_n_u16(vreinterpretq_u16_u8(cmp), 4);
    return vget_lane_u64(vreinterpret_u64_u8(nib), 0) & 0x1111111111111111ULL;
}
static inline size_t swiss_mask_ctz(swiss_mask_t m) {
    return (size_t)(__builtin_ctzll(m) >> 2);
}
#else
typedef const uint8_t *swiss_group_t;
typedef uint32_t swiss_mask_t;

static inline swiss_group_t swiss_group_load(const uint8_t *ctrl_group) {
    return ctrl_group;
}
static inline swiss_mask_t swiss_group_match_byte(swiss_group_t grp, uint8_t tag) {
    uint32_t mask = 0;
    for (uint32_t i = 0; i < 16; i++) {
        if (grp[i] == tag) mask |= (1u << i);
    }
    return mask;
}
static inline swiss_mask_t swiss_group_match_empty_or_deleted(swiss_group_t grp) {
    uint32_t mask = 0;
    for (uint32_t i = 0; i < 16; i++) {
        if (grp[i] & 0x80u) mask |= (1u << i);
    }
    return mask;
}
static inline size_t swiss_mask_ctz(swiss_mask_t m) {
    return (size_t)__builtin_ctz(m);
}
#endif

static inline void swiss_set_ctrl(uint8_t *ctrl, size_t cap, size_t idx, uint8_t val) {
    ctrl[idx] = val;
    if (idx < SWISS_GROUP) ctrl[idx + cap] = val;
}

/* Lemire's 1-instruction fastrange: maps 64-bit hash uniformly to [0, cap) without power-of-2 waste! */
static inline size_t swiss_fastrange(uint64_t h, size_t cap) {
    return (size_t)(((__uint128_t)h * (__uint128_t)cap) >> 64);
}

static inline uint64_t swiss_hash_int(int64_t key, int secure, uint64_t k0, uint64_t k1) {
    if (__builtin_expect(secure == 0, 1)) {
        uint64_t x = (uint64_t)key;
        x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
        return x ^ (x >> 27);
    }
    return grace_siphash13_u64((uint64_t)key, k0, k1);
}

typedef struct {
    int64_t key;
    int64_t val;
} GraceMapEntry;

typedef struct {
    uint8_t *ctrl;
    GraceMapEntry *entries; /* AoS: key + val share ONE cache line! */
    size_t cap;             /* multiple of 16, exact 8/7 sizing -> ~40% less RAM + fits in L3! */
    size_t len;
    size_t growth_left;
    uint64_t k0;
    uint64_t k1;
    int secure;
} GraceMap;

static void grace_map_alloc_table(GraceMap *m, size_t cap) {
    cap = (cap + 15u) & ~(size_t)15u;
    if (cap < 16u) cap = 16u;
    m->cap = cap;
    m->len = 0;
    m->growth_left = (cap * 7) / 8;
    /* Single contiguous allocation for ctrl + entries! */
    size_t ctrl_bytes = ((cap + SWISS_GROUP) + 63u) & ~(size_t)63u;
    size_t total = ctrl_bytes + cap * sizeof(GraceMapEntry);
    uint8_t *raw = (uint8_t *)malloc(total);
    if (!raw) grace_trap("oom", "failed to allocate HashMap");
    grace_hint_hugepage(raw, total);
    m->ctrl = raw;
    m->entries = (GraceMapEntry *)(raw + ctrl_bytes);
    memset(m->ctrl, SWISS_EMPTY, cap + SWISS_GROUP);
}

static GraceMap *grace_map_create(int64_t cap_hint, int secure) {
    GraceMap *m = (GraceMap *)calloc(1, sizeof(GraceMap));
    if (!m) grace_trap("oom", "failed to allocate HashMap");
    m->secure = secure;
    if (secure) {
        uint64_t seed = (uint64_t)(uintptr_t)m ^ 0x243F6A8885A308D3ULL;
        m->k0 = (uint64_t)grace_rand_splitmix64((int64_t)seed);
        m->k1 = (uint64_t)grace_rand_splitmix64((int64_t)m->k0);
    }
    if (cap_hint > 0) {
        size_t need = (size_t)((cap_hint * 8) / 7) + 16;
        grace_map_alloc_table(m, need);
    }
    return m;
}

GraceMap *grace_map_new(void) { return grace_map_create(0, 0); }
GraceMap *grace_map_with_capacity(int64_t cap) { return grace_map_create(cap, 0); }
GraceMap *grace_smap_new(void) { return grace_map_create(0, 1); }
GraceMap *grace_smap_with_capacity(int64_t cap) { return grace_map_create(cap, 1); }

__attribute__((noinline, cold))
static void grace_map_rehash(GraceMap *m, size_t new_cap) {
    uint8_t *old_ctrl = m->ctrl;
    GraceMapEntry *old_entries = m->entries;
    size_t old_cap = m->cap;

    grace_map_alloc_table(m, new_cap);
    size_t cap = m->cap;
    for (size_t i = 0; i < old_cap; i++) {
        if ((old_ctrl[i] & 0x80u) == 0) {
            GraceMapEntry e = old_entries[i];
            uint64_t h = swiss_hash_int(e.key, m->secure, m->k0, m->k1);
            uint8_t h2 = (uint8_t)(h & 0x7Fu);
            size_t pos = swiss_fastrange(h, cap);
            while (1) {
                swiss_group_t grp = swiss_group_load(m->ctrl + pos);
                swiss_mask_t emp = swiss_group_match_byte(grp, SWISS_EMPTY);
                if (emp) {
                    size_t idx = pos + swiss_mask_ctz(emp);
                    if (idx >= cap) idx -= cap;
                    swiss_set_ctrl(m->ctrl, cap, idx, h2);
                    m->entries[idx] = e;
                    m->len++;
                    m->growth_left--;
                    break;
                }
                pos += SWISS_GROUP;
                if (pos >= cap) pos -= cap;
            }
        }
    }
    free(old_ctrl);
}

void grace_map_insert(GraceMap *m, int64_t key, int64_t val) {
    if (__builtin_expect(m->growth_left == 0, 0)) {
        size_t ncap = m->cap == 0 ? 16 : (m->len * 2 < m->cap ? m->cap : m->cap * 2);
        grace_map_rehash(m, ncap);
    }
    size_t cap = m->cap;
    uint64_t h = swiss_hash_int(key, m->secure, m->k0, m->k1);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap);
    int no_tombstones = (m->len + m->growth_left == cap - (cap >> 3));
    size_t first_avail = (size_t)-1;
    while (1) {
        swiss_group_t grp = swiss_group_load(m->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (__builtin_expect(m->entries[idx].key == key, 1)) {
                m->entries[idx].val = val;
                return;
            }
            match &= match - 1;
        }
        swiss_mask_t emp = swiss_group_match_byte(grp, SWISS_EMPTY);
        if (__builtin_expect(emp != 0, 1)) {
            size_t dst;
            if (__builtin_expect(no_tombstones, 1)) {
                dst = pos + swiss_mask_ctz(emp);
                if (dst >= cap) dst -= cap;
                m->growth_left--;
            } else {
                if (first_avail != (size_t)-1) {
                    dst = first_avail;
                } else {
                    swiss_mask_t avail = swiss_group_match_empty_or_deleted(grp);
                    dst = pos + swiss_mask_ctz(avail);
                    if (dst >= cap) dst -= cap;
                }
                if (m->ctrl[dst] == SWISS_EMPTY) m->growth_left--;
            }
            swiss_set_ctrl(m->ctrl, cap, dst, h2);
            m->entries[dst].key = key;
            m->entries[dst].val = val;
            m->len++;
            return;
        }
        if (!no_tombstones && first_avail == (size_t)-1) {
            swiss_mask_t avail = swiss_group_match_empty_or_deleted(grp);
            if (avail) {
                size_t idx = pos + swiss_mask_ctz(avail);
                if (idx >= cap) idx -= cap;
                first_avail = idx;
            }
        }
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_map_get_or(GraceMap *m, int64_t key, int64_t default_val) {
    if (__builtin_expect(!m || m->len == 0, 0)) return default_val;
    size_t cap = m->cap;
    uint64_t h = swiss_hash_int(key, m->secure, m->k0, m->k1);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap);
    while (1) {
        swiss_group_t grp = swiss_group_load(m->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (__builtin_expect(m->entries[idx].key == key, 1)) return m->entries[idx].val;
            match &= match - 1;
        }
        if (__builtin_expect(swiss_group_match_byte(grp, SWISS_EMPTY) != 0, 1)) {
            return default_val;
        }
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_map_contains(GraceMap *m, int64_t key) {
    if (__builtin_expect(!m || m->len == 0, 0)) return 0;
    size_t cap = m->cap;
    uint64_t h = swiss_hash_int(key, m->secure, m->k0, m->k1);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap);
    while (1) {
        swiss_group_t grp = swiss_group_load(m->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (__builtin_expect(m->entries[idx].key == key, 1)) return 1;
            match &= match - 1;
        }
        if (__builtin_expect(swiss_group_match_byte(grp, SWISS_EMPTY) != 0, 1)) return 0;
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_map_remove(GraceMap *m, int64_t key) {
    if (__builtin_expect(!m || m->len == 0, 0)) return 0;
    size_t cap = m->cap;
    uint64_t h = swiss_hash_int(key, m->secure, m->k0, m->k1);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap);
    while (1) {
        swiss_group_t grp = swiss_group_load(m->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (__builtin_expect(m->entries[idx].key == key, 1)) {
                swiss_set_ctrl(m->ctrl, cap, idx, SWISS_DELETED);
                m->len--;
                return 1;
            }
            match &= match - 1;
        }
        if (__builtin_expect(swiss_group_match_byte(grp, SWISS_EMPTY) != 0, 1)) return 0;
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_map_len(GraceMap *m) { return m ? (int64_t)m->len : 0; }

void grace_map_clear(GraceMap *m) {
    if (!m || !m->ctrl) return;
    memset(m->ctrl, SWISS_EMPTY, m->cap + SWISS_GROUP);
    m->len = 0;
    m->growth_left = (m->cap * 7) / 8;
}

int64_t grace_map_sum_values(GraceMap *m) {
    if (!m || !m->ctrl) return 0;
    int64_t s = 0;
    for (size_t i = 0; i < m->cap; i++) {
        if ((m->ctrl[i] & 0x80u) == 0) s += m->entries[i].val;
    }
    return s;
}

void grace_map_free(GraceMap *m) {
    if (!m) return;
    free(m->ctrl);
    free(m);
}

/* ---------- 16-Way SSE2 SwissTable HashSet (Zero-Value-Array + Lemire fastrange) ---------- */

typedef struct {
    uint8_t *ctrl;
    int64_t *keys;
    size_t cap;
    size_t len;
    size_t growth_left;
} GraceSet;

static void grace_set_alloc(GraceSet *s, size_t cap) {
    cap = (cap + 15u) & ~(size_t)15u;
    if (cap < 16u) cap = 16u;
    s->cap = cap;
    s->len = 0;
    s->growth_left = (cap * 7) / 8;
    size_t ctrl_bytes = ((cap + SWISS_GROUP) + 63u) & ~(size_t)63u;
    uint8_t *raw = (uint8_t *)malloc(ctrl_bytes + cap * sizeof(int64_t));
    if (!raw) grace_trap("oom", "failed to allocate HashSet");
    s->ctrl = raw;
    s->keys = (int64_t *)(raw + ctrl_bytes);
    memset(s->ctrl, SWISS_EMPTY, cap + SWISS_GROUP);
}

GraceSet *grace_set_with_capacity(int64_t cap_hint) {
    GraceSet *s = (GraceSet *)calloc(1, sizeof(GraceSet));
    if (!s) grace_trap("oom", "failed to allocate HashSet");
    if (cap_hint > 0) grace_set_alloc(s, (size_t)((cap_hint * 8) / 7) + 16);
    return s;
}

GraceSet *grace_set_new(void) { return grace_set_with_capacity(0); }

__attribute__((noinline, cold))
static void grace_set_rehash(GraceSet *s, size_t new_cap) {
    uint8_t *oc = s->ctrl;
    int64_t *ok = s->keys;
    size_t ocap = s->cap;
    grace_set_alloc(s, new_cap);
    size_t cap = s->cap;
    for (size_t i = 0; i < ocap; i++) {
        if ((oc[i] & 0x80u) == 0) {
            int64_t k = ok[i];
            uint64_t h = swiss_hash_int(k, 0, 0, 0);
            uint8_t h2 = (uint8_t)(h & 0x7Fu);
            size_t pos = swiss_fastrange(h, cap);
            while (1) {
                swiss_group_t grp = swiss_group_load(s->ctrl + pos);
                swiss_mask_t emp = swiss_group_match_byte(grp, SWISS_EMPTY);
                if (emp) {
                    size_t idx = pos + swiss_mask_ctz(emp);
                    if (idx >= cap) idx -= cap;
                    swiss_set_ctrl(s->ctrl, cap, idx, h2);
                    s->keys[idx] = k;
                    s->len++;
                    s->growth_left--;
                    break;
                }
                pos += SWISS_GROUP;
                if (pos >= cap) pos -= cap;
            }
        }
    }
    free(oc);
}

int64_t grace_set_insert(GraceSet *s, int64_t key) {
    if (__builtin_expect(s->growth_left == 0, 0)) {
        size_t ncap = s->cap == 0 ? 16 : (s->len * 2 < s->cap ? s->cap : s->cap * 2);
        grace_set_rehash(s, ncap);
    }
    size_t cap = s->cap;
    uint64_t h = swiss_hash_int(key, 0, 0, 0);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap), first_avail = (size_t)-1;
    while (1) {
        swiss_group_t grp = swiss_group_load(s->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (s->keys[idx] == key) return 0;
            match &= match - 1;
        }
        if (first_avail == (size_t)-1) {
            swiss_mask_t avail = swiss_group_match_empty_or_deleted(grp);
            if (avail) {
                size_t idx = pos + swiss_mask_ctz(avail);
                if (idx >= cap) idx -= cap;
                first_avail = idx;
            }
        }
        swiss_mask_t emp = swiss_group_match_byte(grp, SWISS_EMPTY);
        if (emp) {
            size_t dst;
            if (first_avail != (size_t)-1) dst = first_avail;
            else { dst = pos + swiss_mask_ctz(emp); if (dst >= cap) dst -= cap; }
            if (s->ctrl[dst] == SWISS_EMPTY) s->growth_left--;
            swiss_set_ctrl(s->ctrl, cap, dst, h2);
            s->keys[dst] = key;
            s->len++;
            return 1;
        }
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_set_contains(GraceSet *s, int64_t key) {
    if (!s || s->len == 0) return 0;
    size_t cap = s->cap;
    uint64_t h = swiss_hash_int(key, 0, 0, 0);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap);
    while (1) {
        swiss_group_t grp = swiss_group_load(s->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (s->keys[idx] == key) return 1;
            match &= match - 1;
        }
        if (swiss_group_match_byte(grp, SWISS_EMPTY)) return 0;
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_set_remove(GraceSet *s, int64_t key) {
    if (!s || s->len == 0) return 0;
    size_t cap = s->cap;
    uint64_t h = swiss_hash_int(key, 0, 0, 0);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap);
    while (1) {
        swiss_group_t grp = swiss_group_load(s->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (s->keys[idx] == key) {
                swiss_set_ctrl(s->ctrl, cap, idx, SWISS_DELETED);
                s->len--;
                return 1;
            }
            match &= match - 1;
        }
        if (swiss_group_match_byte(grp, SWISS_EMPTY)) return 0;
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_set_len(GraceSet *s) { return s ? (int64_t)s->len : 0; }
void grace_set_clear(GraceSet *s) {
    if (!s || !s->ctrl) return;
    memset(s->ctrl, SWISS_EMPTY, s->cap + SWISS_GROUP);
    s->len = 0; s->growth_left = (s->cap * 7) / 8;
}
void grace_set_free(GraceSet *s) { if (!s) return; free(s->ctrl); free(s); }

/* ---------- String-Keyed 16-Way SSE2 SwissTable (StrMap) ---------- */

typedef struct {
    char *key;
    int64_t val;
    uint32_t klen;
} GraceStrEntry;

typedef struct {
    uint8_t *ctrl;
    GraceStrEntry *entries;
    size_t cap;
    size_t len;
    size_t growth_left;
} GraceStrMap;

static void grace_strmap_alloc(GraceStrMap *m, size_t cap) {
    cap = (cap + 15u) & ~(size_t)15u;
    if (cap < 16u) cap = 16u;
    m->cap = cap; m->len = 0; m->growth_left = (cap * 7) / 8;
    size_t ctrl_bytes = ((cap + SWISS_GROUP) + 63u) & ~(size_t)63u;
    uint8_t *raw = (uint8_t *)calloc(1, ctrl_bytes + cap * sizeof(GraceStrEntry));
    if (!raw) grace_trap("oom", "failed to allocate StrMap");
    m->ctrl = raw;
    m->entries = (GraceStrEntry *)(raw + ctrl_bytes);
    memset(m->ctrl, SWISS_EMPTY, cap + SWISS_GROUP);
}

GraceStrMap *grace_strmap_with_capacity(int64_t cap_hint) {
    GraceStrMap *m = (GraceStrMap *)calloc(1, sizeof(GraceStrMap));
    if (!m) grace_trap("oom", "failed to allocate StrMap");
    if (cap_hint > 0) grace_strmap_alloc(m, (size_t)((cap_hint * 8) / 7) + 16);
    return m;
}

GraceStrMap *grace_strmap_new(void) { return grace_strmap_with_capacity(0); }

__attribute__((noinline, cold))
static void grace_strmap_rehash(GraceStrMap *m, size_t new_cap) {
    uint8_t *oc = m->ctrl;
    GraceStrEntry *oe = m->entries;
    size_t ocap = m->cap;
    grace_strmap_alloc(m, new_cap);
    size_t cap = m->cap;
    for (size_t i = 0; i < ocap; i++) {
        if ((oc[i] & 0x80u) == 0) {
            GraceStrEntry e = oe[i];
            uint64_t h = grace_wyhash_raw((const uint8_t *)e.key, e.klen, 0x9E3779B97F4A7C15ULL);
            uint8_t h2 = (uint8_t)(h & 0x7Fu);
            size_t pos = swiss_fastrange(h, cap);
            while (1) {
                swiss_group_t grp = swiss_group_load(m->ctrl + pos);
                swiss_mask_t emp = swiss_group_match_byte(grp, SWISS_EMPTY);
                if (emp) {
                    size_t idx = pos + swiss_mask_ctz(emp);
                    if (idx >= cap) idx -= cap;
                    swiss_set_ctrl(m->ctrl, cap, idx, h2);
                    m->entries[idx] = e;
                    m->len++; m->growth_left--;
                    break;
                }
                pos += SWISS_GROUP;
                if (pos >= cap) pos -= cap;
            }
        }
    }
    free(oc);
}

void grace_strmap_insert(GraceStrMap *m, const char *key, int64_t val) {
    if (!key) key = "";
    if (__builtin_expect(m->growth_left == 0, 0)) {
        size_t ncap = m->cap == 0 ? 16 : (m->len * 2 < m->cap ? m->cap : m->cap * 2);
        grace_strmap_rehash(m, ncap);
    }
    size_t cap = m->cap;
    size_t klen = strlen(key);
    uint64_t h = grace_wyhash_raw((const uint8_t *)key, klen, 0x9E3779B97F4A7C15ULL);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap), first_avail = (size_t)-1;
    while (1) {
        swiss_group_t grp = swiss_group_load(m->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (m->entries[idx].klen == (uint32_t)klen && memcmp(m->entries[idx].key, key, klen) == 0) {
                m->entries[idx].val = val;
                return;
            }
            match &= match - 1;
        }
        if (first_avail == (size_t)-1) {
            swiss_mask_t avail = swiss_group_match_empty_or_deleted(grp);
            if (avail) {
                size_t idx = pos + swiss_mask_ctz(avail);
                if (idx >= cap) idx -= cap;
                first_avail = idx;
            }
        }
        swiss_mask_t emp = swiss_group_match_byte(grp, SWISS_EMPTY);
        if (emp) {
            size_t dst;
            if (first_avail != (size_t)-1) dst = first_avail;
            else { dst = pos + swiss_mask_ctz(emp); if (dst >= cap) dst -= cap; }
            if (m->ctrl[dst] == SWISS_EMPTY) m->growth_left--;
            swiss_set_ctrl(m->ctrl, cap, dst, h2);
            char *dup = (char *)malloc(klen + 1);
            memcpy(dup, key, klen + 1);
            m->entries[dst].key = dup;
            m->entries[dst].klen = (uint32_t)klen;
            m->entries[dst].val = val;
            m->len++;
            return;
        }
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_strmap_get_or(GraceStrMap *m, const char *key, int64_t def) {
    if (!m || m->len == 0) return def;
    if (!key) key = "";
    size_t cap = m->cap, klen = strlen(key);
    uint64_t h = grace_wyhash_raw((const uint8_t *)key, klen, 0x9E3779B97F4A7C15ULL);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap);
    while (1) {
        swiss_group_t grp = swiss_group_load(m->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (m->entries[idx].klen == (uint32_t)klen && memcmp(m->entries[idx].key, key, klen) == 0) return m->entries[idx].val;
            match &= match - 1;
        }
        if (swiss_group_match_byte(grp, SWISS_EMPTY)) return def;
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_strmap_contains(GraceStrMap *m, const char *key) {
    if (!m || m->len == 0) return 0;
    if (!key) key = "";
    size_t cap = m->cap, klen = strlen(key);
    uint64_t h = grace_wyhash_raw((const uint8_t *)key, klen, 0x9E3779B97F4A7C15ULL);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap);
    while (1) {
        swiss_group_t grp = swiss_group_load(m->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (m->entries[idx].klen == (uint32_t)klen && memcmp(m->entries[idx].key, key, klen) == 0) return 1;
            match &= match - 1;
        }
        if (swiss_group_match_byte(grp, SWISS_EMPTY)) return 0;
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_strmap_remove(GraceStrMap *m, const char *key) {
    if (!m || m->len == 0) return 0;
    if (!key) key = "";
    size_t cap = m->cap, klen = strlen(key);
    uint64_t h = grace_wyhash_raw((const uint8_t *)key, klen, 0x9E3779B97F4A7C15ULL);
    uint8_t h2 = (uint8_t)(h & 0x7Fu);
    size_t pos = swiss_fastrange(h, cap);
    while (1) {
        swiss_group_t grp = swiss_group_load(m->ctrl + pos);
        swiss_mask_t match = swiss_group_match_byte(grp, h2);
        while (match) {
            size_t idx = pos + swiss_mask_ctz(match);
            if (idx >= cap) idx -= cap;
            if (m->entries[idx].klen == (uint32_t)klen && memcmp(m->entries[idx].key, key, klen) == 0) {
                free(m->entries[idx].key); m->entries[idx].key = NULL;
                swiss_set_ctrl(m->ctrl, cap, idx, SWISS_DELETED);
                m->len--;
                return 1;
            }
            match &= match - 1;
        }
        if (swiss_group_match_byte(grp, SWISS_EMPTY)) return 0;
        pos += SWISS_GROUP;
        if (pos >= cap) pos -= cap;
    }
}

int64_t grace_strmap_len(GraceStrMap *m) { return m ? (int64_t)m->len : 0; }
void grace_strmap_clear(GraceStrMap *m) {
    if (!m || !m->ctrl) return;
    for (size_t i = 0; i < m->cap; i++) {
        if ((m->ctrl[i] & 0x80u) == 0) { free(m->entries[i].key); m->entries[i].key = NULL; }
    }
    memset(m->ctrl, SWISS_EMPTY, m->cap + SWISS_GROUP);
    m->len = 0; m->growth_left = (m->cap * 7) / 8;
}
void grace_strmap_free(GraceStrMap *m) {
    if (!m) return;
    grace_strmap_clear(m);
    free(m->ctrl); free(m);
}
