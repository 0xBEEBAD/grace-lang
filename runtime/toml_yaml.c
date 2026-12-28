/* ============================================================================
 * runtime/toml_yaml.c — Ultra-Fast, Zero-Copy, 16-Byte Flat-Node SIMD
 * TOML v1.0.0 & YAML 1.2 Parsers, Path Engines, JSON Transcoders & Builders
 *
 * Architecture:
 * - Compact 16-byte flat node (`GraceCfgNode`, 4 nodes per 64B cache line)
 * - Zero per-node malloc, zero string duplication (non-owning slices into src)
 * - Lazy doc-wide open-addressed hash table (0 B overhead for small tables <= 16 keys;
 *   O(1) insert/lookup for large tables up to millions of keys, zero O(N^2) blowups)
 * - SIMD-accelerated scanning on both x86_64 (AVX2 / SSE2) and ARM64 (NEON)
 * - Custom fast IEEE-754 decimal float parser (~4 ns, zero locale overhead)
 * - Streaming `TomlBuilder` and `YamlBuilder` with automatic escaping
 * ============================================================================ */

enum {
    CFG_NULL     = 0,
    CFG_BOOL     = 1,
    CFG_INT      = 2,
    CFG_FLOAT    = 3,
    CFG_STR      = 4,
    CFG_STR_ESC  = 5,
    CFG_DATETIME = 6,
    CFG_ARRAY    = 7,
    CFG_TABLE    = 8
};

#define CFG_FLAG_EXPLICIT 1u  /* TOML explicit [table] header defined */
#define CFG_FLAG_INLINE   2u  /* TOML inline table { ... } (frozen) */
#define CFG_FLAG_AOT      4u  /* TOML [[array.of.tables]] array */
#define CFG_FLAG_INDEXED  8u  /* Table children indexed in doc->ht */

#define CFG_KEY_LONG      255u /* Key (off, len, esc) stored in doc->long_keys */
#define CFG_KEY_IN_ARENA  254u /* Short unescaped key stored in doc->arena (off, len in long_keys) */

#define CFG_STYLE_PLAIN   0u
#define CFG_STYLE_DQ      1u  /* Double-quoted (TOML/YAML escapes) */
#define CFG_STYLE_SQ_YAML 2u  /* YAML single-quoted ('' -> ') */
#define CFG_STYLE_ML_TOML 3u  /* TOML multiline basic (line-ending backslash trim + escapes) */

typedef struct {
    /* meta (64 bits):
     *   bits  0..27 : key_off  (28 bits, up to 256 MiB)
     *   bits 28..35 : key_len  (8 bits: 0..253 direct in src; 255 = index into long_keys in key_off)
     *   bits 36..63 : next     (28 bits: next sibling node index, 0 = none) */
    uint64_t meta;
    /* val (64 bits):
     *   bits 60..63 : kind (0..8)
     *   CFG_TABLE / CFG_ARRAY:
     *     bits  0..27 : first_child
     *     bits 28..55 : last_child
     *     bits 56..59 : flags
     *   CFG_STR / CFG_STR_ESC / CFG_DATETIME:
     *     bits  0..27 : str_off
     *     bits 28..55 : str_len
     *     bit  56     : in_arena (0 = src, 1 = arena)
     *     bits 57..59 : style
     *   CFG_INT:
     *     bit  59     : is_big (0 = inline 59-bit signed; 1 = num_pool index in bits 0..27)
     *     bits  0..58 : inline signed 59-bit int or pool index
     *   CFG_FLOAT:
     *     bits  0..27 : num_pool index (stores raw IEEE-754 double bits)
     *   CFG_BOOL:
     *     bit  0      : 0/1 */
    uint64_t val;
} GraceCfgNode;

typedef struct {
    uint32_t off;
    uint32_t len;
    uint8_t in_arena;
} GraceCfgLongKey;

typedef struct {
    const char *src;
    size_t src_len;
    GraceCfgNode *nodes;
    uint32_t count;
    uint32_t cap;
    int64_t *num_pool;
    uint32_t num_count;
    uint32_t num_cap;
    char *arena;
    uint32_t arena_len;
    uint32_t arena_cap;
    GraceCfgLongKey *long_keys;
    uint32_t lk_count;
    uint32_t lk_cap;
    /* Lazy doc-wide flat hash table (allocated only if a table exceeds 16 keys) */
    uint32_t *ht_parent;
    uint32_t *ht_node;
    uint32_t ht_mask;
    uint32_t ht_used;
    int valid;
} GraceCfgDoc;

/* ---------- Compact Node Accessors ---------- */

static inline uint32_t cfg_key_off(const GraceCfgNode *n) { return (uint32_t)(n->meta & 0x0FFFFFFFULL); }
static inline uint32_t cfg_key_len_raw(const GraceCfgNode *n) { return (uint32_t)((n->meta >> 28) & 0xFFULL); }
static inline uint32_t cfg_next(const GraceCfgNode *n) { return (uint32_t)(n->meta >> 36); }
static inline void cfg_set_next(GraceCfgNode *n, uint32_t nxt) {
    n->meta = (n->meta & 0x0000000FFFFFFFFFULL) | ((uint64_t)nxt << 36);
}
static inline void cfg_set_key_direct(GraceCfgNode *n, uint32_t off, uint32_t len) {
    n->meta = (n->meta & 0xFFFFFFF000000000ULL) | ((uint64_t)(len & 0xFFu) << 28) | ((uint64_t)off & 0x0FFFFFFFULL);
}

static inline uint32_t cfg_kind(const GraceCfgNode *n) { return (uint32_t)(n->val >> 60); }
static inline uint32_t cfg_first(const GraceCfgNode *n) { return (uint32_t)(n->val & 0x0FFFFFFFULL); }
static inline uint32_t cfg_last(const GraceCfgNode *n) { return (uint32_t)((n->val >> 28) & 0x0FFFFFFFULL); }
static inline uint32_t cfg_flags(const GraceCfgNode *n) { return (uint32_t)((n->val >> 56) & 0x0FULL); }
static inline void cfg_set_flags(GraceCfgNode *n, uint32_t fl) {
    n->val = (n->val & ~(0x0FULL << 56)) | ((uint64_t)(fl & 0x0Fu) << 56);
}
static inline void cfg_add_flags(GraceCfgNode *n, uint32_t fl) {
    n->val |= ((uint64_t)(fl & 0x0Fu) << 56);
}
static inline uint64_t cfg_pack_cont(uint32_t kind, uint32_t first, uint32_t last, uint32_t flags) {
    return ((uint64_t)kind << 60) | ((uint64_t)(flags & 0x0Fu) << 56) |
           (((uint64_t)last & 0x0FFFFFFFULL) << 28) | ((uint64_t)first & 0x0FFFFFFFULL);
}
static inline uint64_t cfg_pack_str(uint32_t kind, uint32_t off, uint32_t len, uint32_t in_arena, uint32_t style) {
    return ((uint64_t)kind << 60) | ((uint64_t)(style & 7u) << 57) | ((uint64_t)(in_arena & 1u) << 56) |
           (((uint64_t)len & 0x0FFFFFFFULL) << 28) | ((uint64_t)off & 0x0FFFFFFFULL);
}
static inline uint32_t cfg_str_off(const GraceCfgNode *n) { return (uint32_t)(n->val & 0x0FFFFFFFULL); }
static inline uint32_t cfg_str_len(const GraceCfgNode *n) { return (uint32_t)((n->val >> 28) & 0x0FFFFFFFULL); }
static inline uint32_t cfg_str_in_arena(const GraceCfgNode *n) { return (uint32_t)((n->val >> 56) & 1ULL); }
static inline uint32_t cfg_str_style(const GraceCfgNode *n) { return (uint32_t)((n->val >> 57) & 7ULL); }

static inline const char *cfg_node_key_ptr(const GraceCfgDoc *doc, const GraceCfgNode *n, uint32_t *out_len) {
    uint32_t kl = cfg_key_len_raw(n);
    if (__builtin_expect(kl < CFG_KEY_IN_ARENA, 1)) {
        *out_len = kl;
        return doc->src + cfg_key_off(n);
    }
    const GraceCfgLongKey *lk = &doc->long_keys[cfg_key_off(n)];
    *out_len = lk->len;
    return (lk->in_arena ? doc->arena : doc->src) + lk->off;
}

static inline int64_t cfg_int_val(const GraceCfgDoc *doc, const GraceCfgNode *n) {
    uint64_t v = n->val;
    if (__builtin_expect((v & (1ULL << 59)) == 0, 1)) {
        return ((int64_t)(v << 5)) >> 5;
    }
    return doc->num_pool[(uint32_t)(v & 0x0FFFFFFFULL)];
}

static inline double cfg_float_val(const GraceCfgDoc *doc, const GraceCfgNode *n) {
    uint64_t bits = (uint64_t)doc->num_pool[(uint32_t)(n->val & 0x0FFFFFFFULL)];
    double d = 0.0;
    memcpy(&d, &bits, sizeof(double));
    return d;
}

/* ---------- Arena, Pool & Flat Node Growth ---------- */

__attribute__((noinline, cold))
static void cfg_grow_nodes(GraceCfgDoc *doc) {
    uint32_t ncap = doc->cap < 64u ? 64u : (doc->cap + (doc->cap >> 1));
    if (ncap <= doc->cap) ncap = doc->cap + 64u;
    GraceCfgNode *nn = (GraceCfgNode *)realloc(doc->nodes, (size_t)ncap * sizeof(GraceCfgNode));
    if (!nn) grace_trap("oom", "failed to grow config document nodes");
    doc->nodes = nn;
    doc->cap = ncap;
}

static inline uint32_t cfg_alloc_node(GraceCfgDoc *doc, uint64_t val) {
    if (__builtin_expect(doc->count >= doc->cap, 0)) cfg_grow_nodes(doc);
    uint32_t id = doc->count++;
    doc->nodes[id].meta = 0;
    doc->nodes[id].val = val;
    return id;
}

static inline uint32_t cfg_push_num(GraceCfgDoc *doc, int64_t bits) {
    if (__builtin_expect(doc->num_count >= doc->num_cap, 0)) {
        uint32_t ncap = doc->num_cap == 0 ? 64u : (doc->num_cap * 2u);
        int64_t *np = (int64_t *)realloc(doc->num_pool, (size_t)ncap * sizeof(int64_t));
        if (!np) grace_trap("oom", "failed to grow config number pool");
        doc->num_pool = np;
        doc->num_cap = ncap;
    }
    uint32_t idx = doc->num_count++;
    doc->num_pool[idx] = bits;
    return idx;
}

static inline uint64_t cfg_pack_int(GraceCfgDoc *doc, int64_t v) {
    if (__builtin_expect(v >= -(1LL << 58) && v < (1LL << 58), 1)) {
        return ((uint64_t)CFG_INT << 60) | ((uint64_t)v & 0x07FFFFFFFFFFFFFFULL);
    }
    uint32_t idx = cfg_push_num(doc, v);
    return ((uint64_t)CFG_INT << 60) | (1ULL << 59) | (uint64_t)idx;
}

static inline uint64_t cfg_pack_float(GraceCfgDoc *doc, double d) {
    int64_t bits = 0;
    memcpy(&bits, &d, sizeof(double));
    uint32_t idx = cfg_push_num(doc, bits);
    return ((uint64_t)CFG_FLOAT << 60) | (uint64_t)idx;
}

static uint32_t cfg_arena_alloc(GraceCfgDoc *doc, uint32_t need) {
    if (__builtin_expect(doc->arena_len + need > doc->arena_cap, 0)) {
        uint32_t ncap = doc->arena_cap == 0 ? 256u : doc->arena_cap;
        while (ncap < doc->arena_len + need) ncap = ncap + (ncap >> 1) + 64u;
        char *na = (char *)realloc(doc->arena, ncap);
        if (!na) grace_trap("oom", "failed to grow config string arena");
        doc->arena = na;
        doc->arena_cap = ncap;
    }
    uint32_t off = doc->arena_len;
    doc->arena_len += need;
    return off;
}

static uint32_t cfg_push_long_key(GraceCfgDoc *doc, uint32_t off, uint32_t len, uint8_t in_arena) {
    if (__builtin_expect(doc->lk_count >= doc->lk_cap, 0)) {
        uint32_t ncap = doc->lk_cap == 0 ? 32u : doc->lk_cap * 2u;
        GraceCfgLongKey *nl = (GraceCfgLongKey *)realloc(doc->long_keys, (size_t)ncap * sizeof(GraceCfgLongKey));
        if (!nl) grace_trap("oom", "failed to grow config key table");
        doc->long_keys = nl;
        doc->lk_cap = ncap;
    }
    uint32_t idx = doc->lk_count++;
    doc->long_keys[idx].off = off;
    doc->long_keys[idx].len = len;
    doc->long_keys[idx].in_arena = in_arena;
    return idx;
}

static inline void cfg_node_set_key(GraceCfgDoc *doc, uint32_t nid, uint32_t off, uint32_t len, uint8_t in_arena) {
    if (__builtin_expect(!in_arena && len < CFG_KEY_IN_ARENA && off <= 0x0FFFFFFFu, 1)) {
        cfg_set_key_direct(&doc->nodes[nid], off, len);
    } else {
        uint32_t lk = cfg_push_long_key(doc, off, len, in_arena);
        cfg_set_key_direct(&doc->nodes[nid], lk, CFG_KEY_LONG);
    }
}

/* ---------- Lazy Doc-Wide Open-Addressed Hash Index (0 B for small tables <= 16 keys) ---------- */

static inline uint64_t cfg_key_hash(uint32_t parent, const char *k, uint32_t klen) {
    uint64_t h = (uint64_t)parent * 0x9E3779B97F4A7C15ULL;
    if (klen <= 8) {
        uint64_t w = 0;
        if (klen >= 4) {
            uint32_t a, b;
            memcpy(&a, k, 4);
            memcpy(&b, k + klen - 4, 4);
            w = ((uint64_t)a << 32) | (uint64_t)b;
        } else if (klen > 0) {
            w = ((uint64_t)(uint8_t)k[0] << 16) | ((uint64_t)(uint8_t)k[klen >> 1] << 8) | (uint8_t)k[klen - 1];
        }
        h ^= (w ^ ((uint64_t)klen << 56));
        h = (h ^ (h >> 30)) * 0xBF58476D1CE4E5B9ULL;
        return h ^ (h >> 27);
    }
    return grace_wyhash_raw((const uint8_t *)k, klen, h ^ 0x517CC1B727220A95ULL);
}

__attribute__((noinline, cold))
static void cfg_ht_grow(GraceCfgDoc *doc, uint32_t min_cap) {
    uint32_t ncap = doc->ht_mask == 0 ? 64u : ((doc->ht_mask + 1u) * 2u);
    while (ncap < min_cap) ncap *= 2u;
    uint32_t *np = (uint32_t *)calloc(ncap, sizeof(uint32_t));
    uint32_t *nn = (uint32_t *)calloc(ncap, sizeof(uint32_t));
    if (!np || !nn) grace_trap("oom", "failed to grow config hash index");
    uint32_t nmask = ncap - 1u;
    if (doc->ht_mask > 0) {
        uint32_t ocap = doc->ht_mask + 1u;
        for (uint32_t i = 0; i < ocap; i++) {
            uint32_t nid = doc->ht_node[i];
            if (nid == 0) continue;
            uint32_t pid = doc->ht_parent[i];
            uint32_t kl = 0;
            const char *kp = cfg_node_key_ptr(doc, &doc->nodes[nid], &kl);
            uint32_t pos = (uint32_t)cfg_key_hash(pid, kp, kl) & nmask;
            while (nn[pos] != 0) pos = (pos + 1u) & nmask;
            np[pos] = pid;
            nn[pos] = nid;
        }
        free(doc->ht_parent);
        free(doc->ht_node);
    }
    doc->ht_parent = np;
    doc->ht_node = nn;
    doc->ht_mask = nmask;
}

static inline void cfg_ht_put(GraceCfgDoc *doc, uint32_t parent, uint32_t nid, const char *kp, uint32_t kl) {
    if (__builtin_expect((doc->ht_used + 1u) * 4u >= (doc->ht_mask + 1u) * 3u, 0)) {
        cfg_ht_grow(doc, doc->ht_used * 2u + 64u);
    }
    uint32_t mask = doc->ht_mask;
    uint32_t pos = (uint32_t)cfg_key_hash(parent, kp, kl) & mask;
    while (doc->ht_node[pos] != 0) {
        if (doc->ht_parent[pos] == parent) {
            uint32_t ek = 0;
            const char *ep = cfg_node_key_ptr(doc, &doc->nodes[doc->ht_node[pos]], &ek);
            if (ek == kl && memcmp(ep, kp, kl) == 0) {
                doc->ht_node[pos] = nid; /* update to latest for YAML last-wins */
                return;
            }
        }
        pos = (pos + 1u) & mask;
    }
    doc->ht_parent[pos] = parent;
    doc->ht_node[pos] = nid;
    doc->ht_used++;
}

__attribute__((noinline, cold))
static void cfg_table_promote_ht(GraceCfgDoc *doc, uint32_t parent) {
    if (cfg_flags(&doc->nodes[parent]) & CFG_FLAG_INDEXED) return;
    cfg_add_flags(&doc->nodes[parent], CFG_FLAG_INDEXED);
    uint32_t cur = cfg_first(&doc->nodes[parent]);
    while (cur != 0) {
        uint32_t kl = 0;
        const char *kp = cfg_node_key_ptr(doc, &doc->nodes[cur], &kl);
        cfg_ht_put(doc, parent, cur, kp, kl);
        cur = cfg_next(&doc->nodes[cur]);
    }
}

static inline uint32_t cfg_table_find(GraceCfgDoc *doc, uint32_t parent, const char *k, uint32_t klen, uint32_t *out_steps) {
    const GraceCfgNode *nodes = doc->nodes;
    if (__builtin_expect((cfg_flags(&nodes[parent]) & CFG_FLAG_INDEXED) != 0, 0)) {
        if (out_steps) *out_steps = 0;
        uint32_t mask = doc->ht_mask;
        uint32_t pos = (uint32_t)cfg_key_hash(parent, k, klen) & mask;
        const uint32_t *ht_p = doc->ht_parent;
        const uint32_t *ht_n = doc->ht_node;
        while (ht_n[pos] != 0) {
            if (ht_p[pos] == parent) {
                uint32_t nid = ht_n[pos];
                uint32_t kl = 0;
                const char *kp = cfg_node_key_ptr(doc, &nodes[nid], &kl);
                if (kl == klen && (klen == 0 || (kp[0] == k[0] && memcmp(kp, k, klen) == 0))) return nid;
            }
            pos = (pos + 1u) & mask;
        }
        return 0;
    }
    const char *src = doc->src;
    uint32_t cur = cfg_first(&nodes[parent]);
    uint32_t steps = 0;
    uint32_t found = 0;
    char k0 = klen > 0 ? k[0] : '\0';
    while (cur != 0) {
        steps++;
        const GraceCfgNode *cn = &nodes[cur];
        uint32_t raw_kl = cfg_key_len_raw(cn);
        if (__builtin_expect(raw_kl < CFG_KEY_IN_ARENA, 1)) {
            if (raw_kl == klen) {
                const char *kp = src + cfg_key_off(cn);
                if (klen == 0 || (kp[0] == k0 && memcmp(kp, k, klen) == 0)) found = cur;
            }
        } else {
            uint32_t kl = 0;
            const char *kp = cfg_node_key_ptr(doc, cn, &kl);
            if (kl == klen && (klen == 0 || (kp[0] == k0 && memcmp(kp, k, klen) == 0))) found = cur;
        }
        cur = cfg_next(cn);
    }
    if (out_steps) *out_steps = steps;
    return found;
}

/* Early-exit duplicate check for TOML (stops immediately on first match) */
static inline uint32_t cfg_table_has_dup(GraceCfgDoc *doc, uint32_t parent, const char *k, uint32_t klen, uint32_t *out_steps) {
    const GraceCfgNode *nodes = doc->nodes;
    if (__builtin_expect((cfg_flags(&nodes[parent]) & CFG_FLAG_INDEXED) != 0, 0)) {
        return cfg_table_find(doc, parent, k, klen, out_steps);
    }
    const char *src = doc->src;
    uint32_t cur = cfg_first(&nodes[parent]);
    uint32_t steps = 0;
    char k0 = klen > 0 ? k[0] : '\0';
    while (cur != 0) {
        steps++;
        const GraceCfgNode *cn = &nodes[cur];
        uint32_t raw_kl = cfg_key_len_raw(cn);
        if (__builtin_expect(raw_kl < CFG_KEY_IN_ARENA, 1)) {
            if (raw_kl == klen) {
                const char *kp = src + cfg_key_off(cn);
                if (klen == 0 || (kp[0] == k0 && memcmp(kp, k, klen) == 0)) {
                    if (out_steps) *out_steps = steps;
                    return cur;
                }
            }
        } else {
            uint32_t kl = 0;
            const char *kp = cfg_node_key_ptr(doc, cn, &kl);
            if (kl == klen && (klen == 0 || (kp[0] == k0 && memcmp(kp, k, klen) == 0))) {
                if (out_steps) *out_steps = steps;
                return cur;
            }
        }
        cur = cfg_next(cn);
    }
    if (out_steps) *out_steps = steps;
    return 0;
}

static inline void cfg_container_append(GraceCfgDoc *doc, uint32_t parent, uint32_t child) {
    GraceCfgNode *pn = &doc->nodes[parent];
    uint32_t last = cfg_last(pn);
    if (last == 0) {
        pn->val = cfg_pack_cont(cfg_kind(pn), child, child, cfg_flags(pn));
    } else {
        cfg_set_next(&doc->nodes[last], child);
        pn->val = cfg_pack_cont(cfg_kind(pn), cfg_first(pn), child, cfg_flags(pn));
    }
}

static inline void cfg_table_append_indexed(GraceCfgDoc *doc, uint32_t parent, uint32_t child,
                                            const char *kp, uint32_t kl, uint32_t prev_steps) {
    cfg_container_append(doc, parent, child);
    if (__builtin_expect((cfg_flags(&doc->nodes[parent]) & CFG_FLAG_INDEXED) != 0, 0)) {
        cfg_ht_put(doc, parent, child, kp, kl);
    } else if (__builtin_expect(prev_steps >= 16u, 0)) {
        cfg_table_promote_ht(doc, parent);
    }
}

/* ---------- Portable SIMD Scanners (x86_64 AVX2/SSE2 + ARM64 NEON) ---------- */

/* Scan forward to '\n' or '\r' at 16-32 bytes/cycle */
static inline const char *cfg_scan_eol(const char *p, const char *end) {
#if defined(__AVX2__)
    const __m256i vlf = _mm256_set1_epi8('\n');
    const __m256i vcr = _mm256_set1_epi8('\r');
    while (p + 32 <= end) {
        __m256i ch = _mm256_loadu_si256((const __m256i *)p);
        __m256i hit = _mm256_or_si256(_mm256_cmpeq_epi8(ch, vlf), _mm256_cmpeq_epi8(ch, vcr));
        int m = _mm256_movemask_epi8(hit);
        if (m != 0) return p + __builtin_ctz((unsigned int)m);
        p += 32;
    }
#elif defined(__SSE2__)
    const __m128i vlf = _mm_set1_epi8('\n');
    const __m128i vcr = _mm_set1_epi8('\r');
    while (p + 16 <= end) {
        __m128i ch = _mm_loadu_si128((const __m128i *)p);
        __m128i hit = _mm_or_si128(_mm_cmpeq_epi8(ch, vlf), _mm_cmpeq_epi8(ch, vcr));
        int m = _mm_movemask_epi8(hit);
        if (m != 0) return p + __builtin_ctz((unsigned int)m);
        p += 16;
    }
#elif defined(__aarch64__) || defined(__ARM_NEON)
    const uint8x16_t vlf = vdupq_n_u8('\n');
    const uint8x16_t vcr = vdupq_n_u8('\r');
    while (p + 16 <= end) {
        uint8x16_t ch = vld1q_u8((const uint8_t *)p);
        uint8x16_t hit = vorrq_u8(vceqq_u8(ch, vlf), vceqq_u8(ch, vcr));
        uint64_t m = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(hit), 4)), 0);
        if (m != 0) return p + (__builtin_ctzll(m) >> 2);
        p += 16;
    }
#endif
    while (p < end && *p != '\n' && *p != '\r') p++;
    return p;
}

/* Scan double-quoted string for '"', '\\', or control char (< 0x20, excluding \t in TOML handled by caller) */
static inline const char *cfg_scan_dq(const char *p, const char *end) {
#if defined(__AVX2__)
    const __m256i vq = _mm256_set1_epi8('"');
    const __m256i vs = _mm256_set1_epi8('\\');
    const __m256i vc = _mm256_set1_epi8(0x1f);
    while (p + 32 <= end) {
        __m256i ch = _mm256_loadu_si256((const __m256i *)p);
        __m256i hit = _mm256_or_si256(_mm256_or_si256(_mm256_cmpeq_epi8(ch, vq), _mm256_cmpeq_epi8(ch, vs)),
                                      _mm256_cmpeq_epi8(_mm256_max_epu8(ch, vc), vc));
        int m = _mm256_movemask_epi8(hit);
        if (m != 0) return p + __builtin_ctz((unsigned int)m);
        p += 32;
    }
#elif defined(__SSE2__)
    const __m128i vq = _mm_set1_epi8('"');
    const __m128i vs = _mm_set1_epi8('\\');
    const __m128i vc = _mm_set1_epi8(0x1f);
    while (p + 16 <= end) {
        __m128i ch = _mm_loadu_si128((const __m128i *)p);
        __m128i hit = _mm_or_si128(_mm_or_si128(_mm_cmpeq_epi8(ch, vq), _mm_cmpeq_epi8(ch, vs)),
                                   _mm_cmpeq_epi8(_mm_max_epu8(ch, vc), vc));
        int m = _mm_movemask_epi8(hit);
        if (m != 0) return p + __builtin_ctz((unsigned int)m);
        p += 16;
    }
#elif defined(__aarch64__) || defined(__ARM_NEON)
    const uint8x16_t vq = vdupq_n_u8('"');
    const uint8x16_t vs = vdupq_n_u8('\\');
    const uint8x16_t vc = vdupq_n_u8(0x20u);
    while (p + 16 <= end) {
        uint8x16_t ch = vld1q_u8((const uint8_t *)p);
        uint8x16_t hit = vorrq_u8(vorrq_u8(vceqq_u8(ch, vq), vceqq_u8(ch, vs)), vcltq_u8(ch, vc));
        uint64_t m = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(hit), 4)), 0);
        if (m != 0) return p + (__builtin_ctzll(m) >> 2);
        p += 16;
    }
#endif
    while (p < end) {
        uint8_t c = (uint8_t)*p;
        if (c == '"' || c == '\\' || c < 0x20u) return p;
        p++;
    }
    return p;
}

/* Scan single-quoted literal string for '\'' or control char < 0x20 */
static inline const char *cfg_scan_sq(const char *p, const char *end) {
#if defined(__SSE2__)
    const __m128i vq = _mm_set1_epi8('\'');
    const __m128i vc = _mm_set1_epi8(0x1f);
    while (p + 16 <= end) {
        __m128i ch = _mm_loadu_si128((const __m128i *)p);
        __m128i hit = _mm_or_si128(_mm_cmpeq_epi8(ch, vq), _mm_cmpeq_epi8(_mm_max_epu8(ch, vc), vc));
        int m = _mm_movemask_epi8(hit);
        if (m != 0) return p + __builtin_ctz((unsigned int)m);
        p += 16;
    }
#elif defined(__aarch64__) || defined(__ARM_NEON)
    const uint8x16_t vq = vdupq_n_u8('\'');
    const uint8x16_t vc = vdupq_n_u8(0x20u);
    while (p + 16 <= end) {
        uint8x16_t ch = vld1q_u8((const uint8_t *)p);
        uint8x16_t hit = vorrq_u8(vceqq_u8(ch, vq), vcltq_u8(ch, vc));
        uint64_t m = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(hit), 4)), 0);
        if (m != 0) return p + (__builtin_ctzll(m) >> 2);
        p += 16;
    }
#endif
    while (p < end) {
        uint8_t c = (uint8_t)*p;
        if (c == '\'' || c < 0x20u) return p;
        p++;
    }
    return p;
}

/* Scan YAML block line for ':', '#', '\n', '\r' */
static inline const char *cfg_scan_yaml_line(const char *p, const char *end) {
#if defined(__SSE2__)
    const __m128i vcol = _mm_set1_epi8(':');
    const __m128i vhsh = _mm_set1_epi8('#');
    const __m128i vlf  = _mm_set1_epi8('\n');
    const __m128i vcr  = _mm_set1_epi8('\r');
    while (p + 16 <= end) {
        __m128i ch = _mm_loadu_si128((const __m128i *)p);
        __m128i hit = _mm_or_si128(_mm_or_si128(_mm_cmpeq_epi8(ch, vcol), _mm_cmpeq_epi8(ch, vhsh)),
                                   _mm_or_si128(_mm_cmpeq_epi8(ch, vlf),  _mm_cmpeq_epi8(ch, vcr)));
        int m = _mm_movemask_epi8(hit);
        if (m != 0) return p + __builtin_ctz((unsigned int)m);
        p += 16;
    }
#elif defined(__aarch64__) || defined(__ARM_NEON)
    const uint8x16_t vcol = vdupq_n_u8(':');
    const uint8x16_t vhsh = vdupq_n_u8('#');
    const uint8x16_t vlf  = vdupq_n_u8('\n');
    const uint8x16_t vcr  = vdupq_n_u8('\r');
    while (p + 16 <= end) {
        uint8x16_t ch = vld1q_u8((const uint8_t *)p);
        uint8x16_t hit = vorrq_u8(vorrq_u8(vceqq_u8(ch, vcol), vceqq_u8(ch, vhsh)),
                                  vorrq_u8(vceqq_u8(ch, vlf),  vceqq_u8(ch, vcr)));
        uint64_t m = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(hit), 4)), 0);
        if (m != 0) return p + (__builtin_ctzll(m) >> 2);
        p += 16;
    }
#endif
    while (p < end) {
        char c = *p;
        if (c == ':' || c == '#' || c == '\n' || c == '\r') return p;
        p++;
    }
    return p;
}

/* ---------- Fast UTF-8 Codepoint Emitter & Fast Decimal Float Parser ---------- */

static inline size_t cfg_emit_utf8(char *out, uint32_t cp) {
    if (cp < 0x80u) {
        out[0] = (char)cp;
        return 1;
    } else if (cp < 0x800u) {
        out[0] = (char)(0xC0u | (cp >> 6));
        out[1] = (char)(0x80u | (cp & 0x3Fu));
        return 2;
    } else if (cp < 0x10000u) {
        out[0] = (char)(0xE0u | (cp >> 12));
        out[1] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
        out[2] = (char)(0x80u | (cp & 0x3Fu));
        return 3;
    } else if (cp <= 0x10FFFFu) {
        out[0] = (char)(0xF0u | (cp >> 18));
        out[1] = (char)(0x80u | ((cp >> 12) & 0x3Fu));
        out[2] = (char)(0x80u | ((cp >> 6) & 0x3Fu));
        out[3] = (char)(0x80u | (cp & 0x3Fu));
        return 4;
    }
    return 0;
}

static const double CFG_POW10[23] = {
    1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22
};

/* Fast zero-locale IEEE-754 float parser (~4 ns for normal numbers, exact strtod fallback for >18 digits) */
static int cfg_parse_f64_slice(const char *s, size_t len, int allow_underscore, double *out) {
    if (len == 0) return 0;
    size_t i = 0;
    int neg = 0;
    if (s[i] == '-') { neg = 1; i++; }
    else if (s[i] == '+') { i++; }
    if (i >= len) return 0;

    uint64_t mant = 0;
    int digits = 0;
    int frac_digits = 0;
    int has_dot = 0;
    int has_exp = 0;
    int overflow_mant = 0;
    int prev_us = 0;

    while (i < len) {
        char c = s[i];
        if (c >= '0' && c <= '9') {
            prev_us = 0;
            if (digits < 18) { mant = mant * 10ULL + (uint64_t)(c - '0'); }
            else { overflow_mant = 1; }
            digits++;
            i++;
        } else if (allow_underscore && c == '_') {
            if (digits == 0 || prev_us) return 0;
            prev_us = 1;
            i++;
        } else {
            break;
        }
    }
    if (prev_us) return 0;

    if (i < len && s[i] == '.') {
        has_dot = 1;
        i++;
        int fstart = 0;
        while (i < len) {
            char c = s[i];
            if (c >= '0' && c <= '9') {
                prev_us = 0;
                if (digits < 18) {
                    mant = mant * 10ULL + (uint64_t)(c - '0');
                    frac_digits++;
                } else {
                    overflow_mant = 1;
                }
                digits++;
                fstart++;
                i++;
            } else if (allow_underscore && c == '_') {
                if (fstart == 0 || prev_us) return 0;
                prev_us = 1;
                i++;
            } else {
                break;
            }
        }
        if (prev_us || (fstart == 0 && digits == 0)) return 0;
        if (allow_underscore && fstart == 0) return 0; /* TOML requires digit after '.' */
    }
    if (digits == 0) return 0;

    int exp_val = 0;
    if (i < len && (s[i] == 'e' || s[i] == 'E')) {
        has_exp = 1;
        i++;
        int eneg = 0;
        if (i < len && (s[i] == '-' || s[i] == '+')) { eneg = (s[i] == '-'); i++; }
        int edig = 0;
        prev_us = 0;
        while (i < len) {
            char c = s[i];
            if (c >= '0' && c <= '9') {
                prev_us = 0;
                if (exp_val < 10000) exp_val = exp_val * 10 + (c - '0');
                edig++;
                i++;
            } else if (allow_underscore && c == '_') {
                if (edig == 0 || prev_us) return 0;
                prev_us = 1;
                i++;
            } else {
                break;
            }
        }
        if (edig == 0 || prev_us) return 0;
        if (eneg) exp_val = -exp_val;
    }
    if (i != len) return 0;
    if (!has_dot && !has_exp) return 0;

    int total_exp = exp_val - frac_digits;
    if (!overflow_mant && total_exp >= -22 && total_exp <= 22) {
        double d = (double)mant;
        if (total_exp > 0) d *= CFG_POW10[total_exp];
        else if (total_exp < 0) d /= CFG_POW10[-total_exp];
        *out = neg ? -d : d;
        return 1;
    }
    /* Exact fallback via strtod on stack buffer without underscores */
    char tmp[128];
    size_t o = 0;
    for (size_t k = 0; k < len && o < 126; k++) {
        if (s[k] != '_') tmp[o++] = s[k];
    }
    tmp[o] = '\0';
    char *ep = NULL;
    double d = strtod(tmp, &ep);
    if (ep != tmp + o) return 0;
    *out = d;
    return 1;
}

/* Unescape TOML / YAML string slice on read (or into arena for escaped keys) */
static size_t cfg_unescape_buf(const char *s, size_t len, uint32_t style, char *out) {
    size_t o = 0;
    if (style == CFG_STYLE_SQ_YAML) {
        for (size_t i = 0; i < len; i++) {
            if (s[i] == '\'' && i + 1 < len && s[i + 1] == '\'') {
                out[o++] = '\'';
                i++;
            } else {
                out[o++] = s[i];
            }
        }
        out[o] = '\0';
        return o;
    }
    for (size_t i = 0; i < len; i++) {
        if (s[i] == '\\' && i + 1 < len) {
            char e = s[++i];
            if (style == CFG_STYLE_ML_TOML && (e == ' ' || e == '\t' || e == '\r' || e == '\n')) {
                /* TOML line-ending backslash: trims newline + all following spaces/tabs/newlines */
                while (i < len && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n')) i++;
                i--;
                continue;
            }
            switch (e) {
                case '0':  out[o++] = '\0'; break;
                case 'a':  out[o++] = '\a'; break;
                case 'b':  out[o++] = '\b'; break;
                case 't':  out[o++] = '\t'; break;
                case 'n':  out[o++] = '\n'; break;
                case 'v':  out[o++] = '\v'; break;
                case 'f':  out[o++] = '\f'; break;
                case 'r':  out[o++] = '\r'; break;
                case 'e':  out[o++] = 0x1B; break;
                case '"':  out[o++] = '"';  break;
                case '/':  out[o++] = '/';  break;
                case '\\': out[o++] = '\\'; break;
                case ' ':  out[o++] = ' ';  break;
                case '\n': break; /* YAML escaped newline continuation */
                case '\r': if (i + 1 < len && s[i + 1] == '\n') i++; break;
                case 'x':
                    if (i + 2 < len) {
                        int h0 = hex_nibble((uint8_t)s[i + 1]), h1 = hex_nibble((uint8_t)s[i + 2]);
                        if (h0 >= 0 && h1 >= 0) {
                            o += cfg_emit_utf8(out + o, (uint32_t)((h0 << 4) | h1));
                            i += 2;
                            break;
                        }
                    }
                    out[o++] = 'x';
                    break;
                case 'u':
                    if (i + 4 < len) {
                        uint32_t cp = 0;
                        int ok = 1;
                        for (int k = 1; k <= 4; k++) {
                            int h = hex_nibble((uint8_t)s[i + k]);
                            if (h < 0) { ok = 0; break; }
                            cp = (cp << 4) | (uint32_t)h;
                        }
                        if (ok) {
                            o += cfg_emit_utf8(out + o, cp);
                            i += 4;
                            break;
                        }
                    }
                    out[o++] = 'u';
                    break;
                case 'U':
                    if (i + 8 < len) {
                        uint32_t cp = 0;
                        int ok = 1;
                        for (int k = 1; k <= 8; k++) {
                            int h = hex_nibble((uint8_t)s[i + k]);
                            if (h < 0) { ok = 0; break; }
                            cp = (cp << 4) | (uint32_t)h;
                        }
                        if (ok && cp <= 0x10FFFFu) {
                            o += cfg_emit_utf8(out + o, cp);
                            i += 8;
                            break;
                        }
                    }
                    out[o++] = 'U';
                    break;
                default: out[o++] = e; break;
            }
        } else {
            out[o++] = s[i];
        }
    }
    out[o] = '\0';
    return o;
}

static char *cfg_node_to_str(const GraceCfgDoc *doc, const GraceCfgNode *n) {
    uint32_t k = cfg_kind(n);
    if (k == CFG_STR || k == CFG_DATETIME) {
        uint32_t len = cfg_str_len(n);
        const char *base = cfg_str_in_arena(n) ? doc->arena : doc->src;
        char *out = (char *)malloc((size_t)len + 1);
        if (len > 0) memcpy(out, base + cfg_str_off(n), len);
        out[len] = '\0';
        return out;
    }
    if (k == CFG_STR_ESC) {
        uint32_t len = cfg_str_len(n);
        const char *base = cfg_str_in_arena(n) ? doc->arena : doc->src;
        char *out = (char *)malloc((size_t)len + 1);
        cfg_unescape_buf(base + cfg_str_off(n), len, cfg_str_style(n), out);
        return out;
    }
    if (k == CFG_INT) return grace_str_from_i64(cfg_int_val(doc, n));
    if (k == CFG_FLOAT) {
        int64_t bits = doc->num_pool[(uint32_t)(n->val & 0x0FFFFFFFULL)];
        return grace_str_from_f64(bits, -1);
    }
    if (k == CFG_BOOL) {
        const char *b = (n->val & 1ULL) ? "true" : "false";
        size_t bl = strlen(b);
        char *out = (char *)malloc(bl + 1);
        memcpy(out, b, bl + 1);
        return out;
    }
    char *z = (char *)malloc(1);
    z[0] = '\0';
    return z;
}

/* ---------- Shared Document Query, Path Resolution & JSON Transcoder ---------- */

static GraceCfgDoc *cfg_doc_create(const char *s, size_t len) {
    GraceCfgDoc *doc = (GraceCfgDoc *)calloc(1, sizeof(GraceCfgDoc));
    if (!doc) grace_trap("oom", "failed to allocate config document");
    doc->src = s;
    doc->src_len = len;
    /* Sized at ~len/12 + 64 (~1.33x input) -> ZERO reallocs on typical dense configs, minimal Peak RSS! */
    uint32_t cap = (uint32_t)(len / 12u + 64u);
    doc->nodes = (GraceCfgNode *)malloc((size_t)cap * sizeof(GraceCfgNode));
    if (!doc->nodes) grace_trap("oom", "failed to allocate config nodes");
    grace_hint_hugepage(doc->nodes, (size_t)cap * sizeof(GraceCfgNode));
    doc->cap = cap;
    /* Reserve node 0 as null sentinel; root document sits at node 1 */
    doc->nodes[0].meta = 0;
    doc->nodes[0].val = 0;
    doc->count = 1;
    return doc;
}

static void cfg_doc_free(GraceCfgDoc *doc) {
    if (!doc) return;
    free(doc->nodes);
    free(doc->num_pool);
    free(doc->arena);
    free(doc->long_keys);
    free(doc->ht_parent);
    free(doc->ht_node);
    free(doc);
}

static uint32_t cfg_container_len(const GraceCfgDoc *doc, uint32_t nid) {
    if (nid == 0 || nid >= doc->count) return 0;
    uint32_t k = cfg_kind(&doc->nodes[nid]);
    if (k != CFG_TABLE && k != CFG_ARRAY) return 0;
    uint32_t cnt = 0;
    uint32_t cur = cfg_first(&doc->nodes[nid]);
    while (cur != 0) {
        cnt++;
        cur = cfg_next(&doc->nodes[cur]);
    }
    return cnt;
}

static uint32_t cfg_array_at(const GraceCfgDoc *doc, uint32_t arr_id, int64_t idx) {
    if (idx < 0 || arr_id == 0 || arr_id >= doc->count) return 0;
    if (cfg_kind(&doc->nodes[arr_id]) != CFG_ARRAY) return 0;
    uint32_t cur = cfg_first(&doc->nodes[arr_id]);
    int64_t i = 0;
    while (cur != 0) {
        if (i == idx) return cur;
        cur = cfg_next(&doc->nodes[cur]);
        i++;
    }
    return 0;
}

/* Query key in a table, lazily indexing large tables (>16 children) for O(1) repeated queries */
static uint32_t cfg_table_lookup_lazy(GraceCfgDoc *doc, uint32_t tbl_id, const char *k, uint32_t klen) {
    uint32_t steps = 0;
    uint32_t hit = cfg_table_find(doc, tbl_id, k, klen, &steps);
    if (__builtin_expect(steps > 16u && (cfg_flags(&doc->nodes[tbl_id]) & CFG_FLAG_INDEXED) == 0, 0)) {
        cfg_table_promote_ht(doc, tbl_id);
    }
    return hit;
}

static uint32_t cfg_resolve_path(GraceCfgDoc *doc, const char *path) {
    if (!doc || !doc->valid || doc->count <= 1 || !path || !path[0]) return 0;
    uint32_t cur = 1;
    const char *p = path;
    while (*p) {
        const char *dot = strchr(p, '.');
        uint32_t slen = dot ? (uint32_t)(dot - p) : (uint32_t)strlen(p);
        uint32_t k = cfg_kind(&doc->nodes[cur]);
        if (k == CFG_TABLE) {
            cur = cfg_table_lookup_lazy(doc, cur, p, slen);
            if (cur == 0) return 0;
        } else if (k == CFG_ARRAY) {
            int64_t idx = 0;
            if (slen == 0) return 0;
            for (uint32_t i = 0; i < slen; i++) {
                if (p[i] < '0' || p[i] > '9') return 0;
                idx = idx * 10 + (p[i] - '0');
            }
            cur = cfg_array_at(doc, cur, idx);
            if (cur == 0) return 0;
        } else {
            return 0;
        }
        if (!dot) break;
        p = dot + 1;
    }
    return cur;
}

static void cfg_emit_json_str(GraceStrBuilder *sb, const char *s, size_t len) {
    grace_sb_push_byte(sb, '"');
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        switch (c) {
            case '"':  grace_sb_push_mem(sb, "\\\"", 2); break;
            case '\\': grace_sb_push_mem(sb, "\\\\", 2); break;
            case '\b': grace_sb_push_mem(sb, "\\b", 2); break;
            case '\f': grace_sb_push_mem(sb, "\\f", 2); break;
            case '\n': grace_sb_push_mem(sb, "\\n", 2); break;
            case '\r': grace_sb_push_mem(sb, "\\r", 2); break;
            case '\t': grace_sb_push_mem(sb, "\\t", 2); break;
            default:
                if (c < 0x20u) {
                    char esc[7];
                    snprintf(esc, sizeof(esc), "\\u%04x", (unsigned)c);
                    grace_sb_push_mem(sb, esc, 6);
                } else {
                    grace_sb_push_byte(sb, (int64_t)c);
                }
                break;
        }
    }
    grace_sb_push_byte(sb, '"');
}

static void cfg_node_to_json_rec(const GraceCfgDoc *doc, uint32_t nid, GraceStrBuilder *sb, int depth) {
    if (nid == 0 || nid >= doc->count || depth > 128) {
        grace_sb_push_mem(sb, "null", 4);
        return;
    }
    const GraceCfgNode *n = &doc->nodes[nid];
    uint32_t k = cfg_kind(n);
    if (k == CFG_NULL) {
        grace_sb_push_mem(sb, "null", 4);
    } else if (k == CFG_BOOL) {
        if (n->val & 1ULL) grace_sb_push_mem(sb, "true", 4);
        else grace_sb_push_mem(sb, "false", 5);
    } else if (k == CFG_INT) {
        grace_sb_push_i64(sb, cfg_int_val(doc, n));
    } else if (k == CFG_FLOAT) {
        double d = cfg_float_val(doc, n);
        if (d != d || d > 1e308 || d < -1e308) {
            grace_sb_push_mem(sb, "null", 4);
        } else {
            grace_sb_push_f64(sb, doc->num_pool[(uint32_t)(n->val & 0x0FFFFFFFULL)]);
        }
    } else if (k == CFG_STR || k == CFG_DATETIME) {
        const char *base = cfg_str_in_arena(n) ? doc->arena : doc->src;
        cfg_emit_json_str(sb, base + cfg_str_off(n), cfg_str_len(n));
    } else if (k == CFG_STR_ESC) {
        char *u = cfg_node_to_str(doc, n);
        cfg_emit_json_str(sb, u, strlen(u));
        free(u);
    } else if (k == CFG_ARRAY) {
        grace_sb_push_byte(sb, '[');
        uint32_t cur = cfg_first(n);
        int first = 1;
        while (cur != 0) {
            if (!first) grace_sb_push_byte(sb, ',');
            first = 0;
            cfg_node_to_json_rec(doc, cur, sb, depth + 1);
            cur = cfg_next(&doc->nodes[cur]);
        }
        grace_sb_push_byte(sb, ']');
    } else if (k == CFG_TABLE) {
        grace_sb_push_byte(sb, '{');
        uint32_t cur = cfg_first(n);
        int first = 1;
        while (cur != 0) {
            if (!first) grace_sb_push_byte(sb, ',');
            first = 0;
            uint32_t kl = 0;
            const char *kp = cfg_node_key_ptr(doc, &doc->nodes[cur], &kl);
            cfg_emit_json_str(sb, kp, kl);
            grace_sb_push_byte(sb, ':');
            cfg_node_to_json_rec(doc, cur, sb, depth + 1);
            cur = cfg_next(&doc->nodes[cur]);
        }
        grace_sb_push_byte(sb, '}');
    }
}

static char *cfg_doc_to_json(const GraceCfgDoc *doc) {
    if (!doc || !doc->valid || doc->count <= 1) {
        char *z = (char *)malloc(5);
        memcpy(z, "null", 5);
        return z;
    }
    GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)(doc->src_len + 64u));
    cfg_node_to_json_rec(doc, 1, sb, 0);
    char *res = grace_sb_finish(sb);
    grace_sb_free(sb);
    return res;
}

static GraceStrVec *cfg_doc_keys(const GraceCfgDoc *doc) {
    GraceStrVec *v = grace_strvec_new();
    if (!doc || !doc->valid || doc->count <= 1 || cfg_kind(&doc->nodes[1]) != CFG_TABLE) return v;
    uint32_t cur = cfg_first(&doc->nodes[1]);
    while (cur != 0) {
        uint32_t kl = 0;
        const char *kp = cfg_node_key_ptr(doc, &doc->nodes[cur], &kl);
        char *s = (char *)malloc((size_t)kl + 1);
        if (kl > 0) memcpy(s, kp, kl);
        s[kl] = '\0';
        grace_strvec_push(v, s);
        free(s);
        cur = cfg_next(&doc->nodes[cur]);
    }
    return v;
}

/* ============================================================================
 * PART 1: TOML v1.0.0 SIMD ZERO-COPY PARSER (`std.toml`)
 * ============================================================================ */

static const uint8_t TOML_BARE[256] = {
    ['0']=1,['1']=1,['2']=1,['3']=1,['4']=1,['5']=1,['6']=1,['7']=1,['8']=1,['9']=1,
    ['A']=1,['B']=1,['C']=1,['D']=1,['E']=1,['F']=1,['G']=1,['H']=1,['I']=1,['J']=1,
    ['K']=1,['L']=1,['M']=1,['N']=1,['O']=1,['P']=1,['Q']=1,['R']=1,['S']=1,['T']=1,
    ['U']=1,['V']=1,['W']=1,['X']=1,['Y']=1,['Z']=1,
    ['a']=1,['b']=1,['c']=1,['d']=1,['e']=1,['f']=1,['g']=1,['h']=1,['i']=1,['j']=1,
    ['k']=1,['l']=1,['m']=1,['n']=1,['o']=1,['p']=1,['q']=1,['r']=1,['s']=1,['t']=1,
    ['u']=1,['v']=1,['w']=1,['x']=1,['y']=1,['z']=1,
    ['-']=1,['_']=1
};

static inline const char *toml_skip_ws(const char *p, const char *end) {
    while (p < end && (*p == ' ' || *p == '\t')) p++;
    return p;
}

static inline const char *toml_skip_ws_nl_comments(const char *p, const char *end) {
    while (p < end) {
        char c = *p;
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') { p++; continue; }
        if (c == '#') {
            p = cfg_scan_eol(p + 1, end);
            continue;
        }
        break;
    }
    return p;
}

static inline const char *toml_skip_line_end(const char *p, const char *end, int *ok) {
    p = toml_skip_ws(p, end);
    if (p < end && *p == '#') p = cfg_scan_eol(p + 1, end);
    if (p >= end) { *ok = 1; return p; }
    if (*p == '\r') { p++; if (p < end && *p == '\n') p++; *ok = 1; return p; }
    if (*p == '\n') { *ok = 1; return p + 1; }
    *ok = 0;
    return p;
}

typedef struct {
    uint32_t off;
    uint32_t len;
    uint8_t in_arena;
} TomlKeySeg;

static const char *toml_parse_key_seg(GraceCfgDoc *doc, const char *p, const char *end, TomlKeySeg *seg) {
    if (p >= end) return NULL;
    char c = *p;
    if (TOML_BARE[(uint8_t)c]) {
        const char *st = p++;
        while (p < end && TOML_BARE[(uint8_t)*p]) p++;
        seg->off = (uint32_t)(st - doc->src);
        seg->len = (uint32_t)(p - st);
        seg->in_arena = 0;
        return p;
    }
    if (c == '"') {
        p++;
        const char *st = p;
        int has_esc = 0;
        while (1) {
            p = cfg_scan_dq(p, end);
            if (p >= end) return NULL;
            uint8_t ch = (uint8_t)*p;
            if (ch == '"') {
                uint32_t rlen = (uint32_t)(p - st);
                p++;
                if (!has_esc) {
                    seg->off = (uint32_t)(st - doc->src);
                    seg->len = rlen;
                    seg->in_arena = 0;
                } else {
                    uint32_t aoff = cfg_arena_alloc(doc, rlen + 1u);
                    size_t ulen = cfg_unescape_buf(st, rlen, CFG_STYLE_DQ, doc->arena + aoff);
                    doc->arena_len = aoff + (uint32_t)ulen;
                    seg->off = aoff;
                    seg->len = (uint32_t)ulen;
                    seg->in_arena = 1;
                }
                return p;
            }
            if (ch == '\\') {
                has_esc = 1;
                p++;
                if (p >= end) return NULL;
                char e = *p++;
                if (e == 'b' || e == 't' || e == 'n' || e == 'f' || e == 'r' || e == '"' || e == '\\') continue;
                if (e == 'u') {
                    if (p + 4 > end) return NULL;
                    for (int k = 0; k < 4; k++) if (hex_nibble((uint8_t)p[k]) < 0) return NULL;
                    p += 4;
                    continue;
                }
                if (e == 'U') {
                    if (p + 8 > end) return NULL;
                    for (int k = 0; k < 8; k++) if (hex_nibble((uint8_t)p[k]) < 0) return NULL;
                    p += 8;
                    continue;
                }
                return NULL;
            }
            if (ch == '\t') { p++; continue; }
            return NULL;
        }
    }
    if (c == '\'') {
        p++;
        const char *st = p;
        while (1) {
            p = cfg_scan_sq(p, end);
            if (p >= end) return NULL;
            uint8_t ch = (uint8_t)*p;
            if (ch == '\'') {
                seg->off = (uint32_t)(st - doc->src);
                seg->len = (uint32_t)(p - st);
                seg->in_arena = 0;
                return p + 1;
            }
            if (ch == '\t') { p++; continue; }
            return NULL;
        }
    }
    return NULL;
}

static const char *toml_parse_key_path(GraceCfgDoc *doc, const char *p, const char *end,
                                       TomlKeySeg *segs, int *n_out) {
    int n = 0;
    while (n < 64) {
        p = toml_skip_ws(p, end);
        p = toml_parse_key_seg(doc, p, end, &segs[n]);
        if (!p) return NULL;
        n++;
        p = toml_skip_ws(p, end);
        if (p < end && *p == '.') {
            p++;
            continue;
        }
        break;
    }
    if (n == 0 || (p < end && *p == '.')) return NULL;
    *n_out = n;
    return p;
}

static inline const char *toml_seg_ptr(const GraceCfgDoc *doc, const TomlKeySeg *seg) {
    return (seg->in_arena ? doc->arena : doc->src) + seg->off;
}

/* Walk/create intermediate tables for [a.b.c], [[a.b]], or dotted key a.b.c = v */
static uint32_t toml_resolve_parent(GraceCfgDoc *doc, uint32_t start, const TomlKeySeg *segs, int count, int via_header) {
    uint32_t cur = start;
    for (int i = 0; i < count; i++) {
        const char *kp = toml_seg_ptr(doc, &segs[i]);
        uint32_t kl = segs[i].len;
        uint32_t steps = 0;
        uint32_t hit = cfg_table_find(doc, cur, kp, kl, &steps);
        if (hit != 0) {
            uint32_t hk = cfg_kind(&doc->nodes[hit]);
            if (hk == CFG_TABLE) {
                if ((cfg_flags(&doc->nodes[hit]) & CFG_FLAG_INLINE) != 0) return 0; /* inline tables are immutable */
                cur = hit;
            } else if (hk == CFG_ARRAY && (cfg_flags(&doc->nodes[hit]) & CFG_FLAG_AOT) != 0) {
                if (!via_header) return 0; /* dotted key cannot descend into [[aot]] unless inside header */
                cur = cfg_last(&doc->nodes[hit]);
                if (cur == 0) return 0;
            } else {
                return 0;
            }
        } else {
            uint32_t nt = cfg_alloc_node(doc, cfg_pack_cont(CFG_TABLE, 0, 0, 0));
            cfg_node_set_key(doc, nt, segs[i].off, kl, segs[i].in_arena);
            cfg_table_append_indexed(doc, cur, nt, kp, kl, steps);
            cur = nt;
        }
    }
    return cur;
}

static const char *toml_parse_value(GraceCfgDoc *doc, const char *p, const char *end, uint64_t *out_val, int depth);

static const char *toml_parse_string(GraceCfgDoc *doc, const char *p, const char *end, uint64_t *out_val) {
    if (*p == '"') {
        if (p + 2 < end && p[1] == '"' && p[2] == '"') {
            /* Multi-line basic string """...""" */
            p += 3;
            if (p < end && *p == '\r' && p + 1 < end && p[1] == '\n') p += 2;
            else if (p < end && *p == '\n') p++;
            const char *st = p;
            int has_esc = 0;
            while (p < end) {
                p = cfg_scan_dq(p, end);
                if (p >= end) return NULL;
                uint8_t ch = (uint8_t)*p;
                if (ch == '"') {
                    if (p + 2 < end && p[1] == '"' && p[2] == '"') {
                        /* Up to 2 extra quotes allowed at the end: """" or """"" */
                        const char *qend = p + 3;
                        while (qend < end && *qend == '"' && (qend - (p + 3)) < 2) qend++;
                        const char *content_end = qend - 3;
                        uint32_t kind = has_esc ? CFG_STR_ESC : CFG_STR;
                        *out_val = cfg_pack_str(kind, (uint32_t)(st - doc->src),
                                                (uint32_t)(content_end - st), 0, CFG_STYLE_ML_TOML);
                        return qend;
                    }
                    p++;
                    continue;
                }
                if (ch == '\\') {
                    has_esc = 1;
                    p++;
                    if (p >= end) return NULL;
                    char e = *p++;
                    if (e == ' ' || e == '\t' || e == '\r' || e == '\n') {
                        /* Verify line-ending backslash has a newline before non-ws */
                        int saw_nl = (e == '\n' || e == '\r');
                        while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) {
                            if (*p == '\n' || *p == '\r') saw_nl = 1;
                            p++;
                        }
                        if (!saw_nl) return NULL;
                        continue;
                    }
                    if (e == 'b' || e == 't' || e == 'n' || e == 'f' || e == 'r' || e == '"' || e == '\\') continue;
                    if (e == 'u') {
                        if (p + 4 > end) return NULL;
                        for (int k = 0; k < 4; k++) if (hex_nibble((uint8_t)p[k]) < 0) return NULL;
                        p += 4;
                        continue;
                    }
                    if (e == 'U') {
                        if (p + 8 > end) return NULL;
                        for (int k = 0; k < 8; k++) if (hex_nibble((uint8_t)p[k]) < 0) return NULL;
                        p += 8;
                        continue;
                    }
                    return NULL;
                }
                if (ch == '\t' || ch == '\n' || ch == '\r') { p++; continue; }
                return NULL;
            }
            return NULL;
        }
        /* Single-line basic string "..." */
        p++;
        const char *st = p;
        int has_esc = 0;
        while (1) {
            p = cfg_scan_dq(p, end);
            if (p >= end) return NULL;
            uint8_t ch = (uint8_t)*p;
            if (__builtin_expect(ch == '"', 1)) {
                uint32_t kind = has_esc ? CFG_STR_ESC : CFG_STR;
                *out_val = cfg_pack_str(kind, (uint32_t)(st - doc->src),
                                        (uint32_t)(p - st), 0, CFG_STYLE_DQ);
                return p + 1;
            }
            if (ch == '\\') {
                has_esc = 1;
                p++;
                if (p >= end) return NULL;
                char e = *p++;
                if (e == 'b' || e == 't' || e == 'n' || e == 'f' || e == 'r' || e == '"' || e == '\\') continue;
                if (e == 'u') {
                    if (p + 4 > end) return NULL;
                    for (int k = 0; k < 4; k++) if (hex_nibble((uint8_t)p[k]) < 0) return NULL;
                    p += 4;
                    continue;
                }
                if (e == 'U') {
                    if (p + 8 > end) return NULL;
                    for (int k = 0; k < 8; k++) if (hex_nibble((uint8_t)p[k]) < 0) return NULL;
                    p += 8;
                    continue;
                }
                return NULL;
            }
            if (ch == '\t') { p++; continue; }
            return NULL;
        }
    }
    /* Literal string '...' or '''...''' */
    if (p + 2 < end && p[1] == '\'' && p[2] == '\'') {
        p += 3;
        if (p < end && *p == '\r' && p + 1 < end && p[1] == '\n') p += 2;
        else if (p < end && *p == '\n') p++;
        const char *st = p;
        while (p < end) {
            p = cfg_scan_sq(p, end);
            if (p >= end) return NULL;
            uint8_t ch = (uint8_t)*p;
            if (ch == '\'') {
                if (p + 2 < end && p[1] == '\'' && p[2] == '\'') {
                    const char *qend = p + 3;
                    while (qend < end && *qend == '\'' && (qend - (p + 3)) < 2) qend++;
                    const char *content_end = qend - 3;
                    *out_val = cfg_pack_str(CFG_STR, (uint32_t)(st - doc->src),
                                            (uint32_t)(content_end - st), 0, CFG_STYLE_PLAIN);
                    return qend;
                }
                p++;
                continue;
            }
            if (ch == '\t' || ch == '\n' || ch == '\r') { p++; continue; }
            return NULL;
        }
        return NULL;
    }
    p++;
    const char *st = p;
    while (1) {
        p = cfg_scan_sq(p, end);
        if (p >= end) return NULL;
        uint8_t ch = (uint8_t)*p;
        if (__builtin_expect(ch == '\'', 1)) {
            *out_val = cfg_pack_str(CFG_STR, (uint32_t)(st - doc->src),
                                    (uint32_t)(p - st), 0, CFG_STYLE_PLAIN);
            return p + 1;
        }
        if (ch == '\t') { p++; continue; }
        return NULL;
    }
}

static int toml_is_delim(char c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '#' || c == ',' || c == ']' || c == '}';
}

static const char *toml_parse_scalar(GraceCfgDoc *doc, const char *p, const char *end, uint64_t *out_val) {
    /* Ultra-fast single-pass decimal integer fast path (most common non-string TOML scalar!) */
    if (__builtin_expect(p < end, 1)) {
        unsigned char c0 = (unsigned char)*p;
        if (c0 >= '1' && c0 <= '9') {
            uint64_t uv = (uint64_t)(c0 - '0');
            const char *q = p + 1;
            int digits = 1;
            while (q < end && (unsigned char)(*q - '0') <= 9u && digits < 18) {
                uv = uv * 10ULL + (uint64_t)(*q - '0');
                q++; digits++;
            }
            if (__builtin_expect(q >= end || toml_is_delim(*q), 1)) {
                *out_val = ((uint64_t)CFG_INT << 60) | (uv & 0x07FFFFFFFFFFFFFFULL);
                return q;
            }
        } else if (c0 == '0' && (p + 1 >= end || toml_is_delim(p[1]))) {
            *out_val = ((uint64_t)CFG_INT << 60);
            return p + 1;
        } else if (c0 == 't' && p + 4 <= end && memcmp(p, "true", 4) == 0 && (p + 4 >= end || toml_is_delim(p[4]))) {
            *out_val = ((uint64_t)CFG_BOOL << 60) | 1ULL;
            return p + 4;
        } else if (c0 == 'f' && p + 5 <= end && memcmp(p, "false", 5) == 0 && (p + 5 >= end || toml_is_delim(p[5]))) {
            *out_val = ((uint64_t)CFG_BOOL << 60);
            return p + 5;
        }
    }
    const char *st = p;
    /* Scan token end (allow single space inside RFC 3339 datetime like "1979-05-27 07:32:00Z") */
    while (p < end && !toml_is_delim(*p)) p++;
    size_t len = (size_t)(p - st);
    if (len == 0) return NULL;

    /* Booleans */
    if (len == 4 && memcmp(st, "true", 4) == 0) { *out_val = ((uint64_t)CFG_BOOL << 60) | 1ULL; return p; }
    if (len == 5 && memcmp(st, "false", 5) == 0) { *out_val = ((uint64_t)CFG_BOOL << 60); return p; }

    /* Special floats: inf, +inf, -inf, nan, +nan, -nan */
    if ((len == 3 && memcmp(st, "inf", 3) == 0) || (len == 4 && memcmp(st, "+inf", 4) == 0)) {
        *out_val = cfg_pack_float(doc, __builtin_inf());
        return p;
    }
    if (len == 4 && memcmp(st, "-inf", 4) == 0) {
        *out_val = cfg_pack_float(doc, -__builtin_inf());
        return p;
    }
    if ((len == 3 && memcmp(st, "nan", 3) == 0) || (len == 4 && (memcmp(st, "+nan", 4) == 0 || memcmp(st, "-nan", 4) == 0))) {
        *out_val = cfg_pack_float(doc, __builtin_nan(""));
        return p;
    }

    /* RFC 3339 Date / Time / DateTime check */
    if ((len >= 10 && st[4] == '-' && st[7] == '-' && st[0] >= '0' && st[0] <= '9') ||
        (len >= 8 && st[2] == ':' && st[5] == ':' && st[0] >= '0' && st[0] <= '9')) {
        /* Handle space-separated datetime "YYYY-MM-DD HH:MM:SS..." */
        if (len == 10 && p + 6 <= end && *p == ' ' && p[1] >= '0' && p[1] <= '9' && p[3] == ':') {
            p++;
            while (p < end && !toml_is_delim(*p)) p++;
            len = (size_t)(p - st);
        }
        *out_val = cfg_pack_str(CFG_DATETIME, (uint32_t)(st - doc->src), (uint32_t)len, 0, CFG_STYLE_PLAIN);
        return p;
    }

    /* Hex / Octal / Binary integers */
    if (len >= 3 && st[0] == '0' && (st[1] == 'x' || st[1] == 'o' || st[1] == 'b')) {
        uint64_t base = (st[1] == 'x') ? 16ULL : ((st[1] == 'o') ? 8ULL : 2ULL);
        uint64_t uv = 0;
        int digs = 0, prev_us = 0;
        for (size_t i = 2; i < len; i++) {
            char c = st[i];
            if (c == '_') {
                if (digs == 0 || prev_us) return NULL;
                prev_us = 1;
                continue;
            }
            prev_us = 0;
            int d = hex_nibble((uint8_t)c);
            if (d < 0 || (uint64_t)d >= base) return NULL;
            uv = uv * base + (uint64_t)d;
            digs++;
        }
        if (digs == 0 || prev_us) return NULL;
        *out_val = cfg_pack_int(doc, (int64_t)uv);
        return p;
    }

    /* Try fast integer first (most common numeric case!) */
    size_t i = 0;
    int neg = 0;
    if (st[0] == '-') { neg = 1; i = 1; }
    else if (st[0] == '+') { i = 1; }
    if (i < len && st[i] >= '0' && st[i] <= '9') {
        int is_float = 0;
        for (size_t k = i; k < len; k++) {
            if (st[k] == '.' || st[k] == 'e' || st[k] == 'E') { is_float = 1; break; }
        }
        if (!is_float) {
            /* Reject leading zeros like 01 or -00 */
            if (st[i] == '0' && i + 1 < len) return NULL;
            uint64_t uv = 0;
            int digs = 0, prev_us = 0;
            for (; i < len; i++) {
                char c = st[i];
                if (c >= '0' && c <= '9') {
                    prev_us = 0;
                    uv = uv * 10ULL + (uint64_t)(c - '0');
                    digs++;
                } else if (c == '_') {
                    if (digs == 0 || prev_us) return NULL;
                    prev_us = 1;
                } else {
                    return NULL;
                }
            }
            if (digs == 0 || prev_us) return NULL;
            int64_t iv = neg ? -(int64_t)uv : (int64_t)uv;
            *out_val = cfg_pack_int(doc, iv);
            return p;
        }
        /* Float: reject leading zero before digit like 01.5 */
        if (st[i] == '0' && i + 1 < len && st[i + 1] >= '0' && st[i + 1] <= '9') return NULL;
        double dv = 0.0;
        if (!cfg_parse_f64_slice(st, len, 1, &dv)) return NULL;
        *out_val = cfg_pack_float(doc, dv);
        return p;
    }
    return NULL;
}

static const char *toml_parse_value(GraceCfgDoc *doc, const char *p, const char *end, uint64_t *out_val, int depth) {
    if (depth > 128 || p >= end) return NULL;
    char c = *p;
    if (c == '"' || c == '\'') {
        return toml_parse_string(doc, p, end, out_val);
    }
    if (c == '[') {
        p++;
        uint32_t arr = cfg_alloc_node(doc, cfg_pack_cont(CFG_ARRAY, 0, 0, 0));
        while (1) {
            p = toml_skip_ws_nl_comments(p, end);
            if (p >= end) return NULL;
            if (*p == ']') { p++; break; }
            uint64_t ev = 0;
            p = toml_parse_value(doc, p, end, &ev, depth + 1);
            if (!p) return NULL;
            uint32_t elem;
            uint32_t ek = (uint32_t)(ev >> 60);
            if (ek == CFG_ARRAY || ek == CFG_TABLE) {
                /* Nested container already allocated at index stored in lower bits */
                elem = (uint32_t)(ev & 0x0FFFFFFFULL);
            } else {
                elem = cfg_alloc_node(doc, ev);
            }
            cfg_container_append(doc, arr, elem);
            p = toml_skip_ws_nl_comments(p, end);
            if (p >= end) return NULL;
            if (*p == ',') { p++; continue; }
            if (*p == ']') { p++; break; }
            return NULL;
        }
        /* Return tagged node index sentinel so caller uses existing allocated container node */
        *out_val = ((uint64_t)CFG_ARRAY << 60) | (uint64_t)arr;
        return p;
    }
    if (c == '{') {
        p++;
        uint32_t tbl = cfg_alloc_node(doc, cfg_pack_cont(CFG_TABLE, 0, 0, CFG_FLAG_INLINE));
        p = toml_skip_ws(p, end);
        if (p < end && *p == '}') {
            *out_val = ((uint64_t)CFG_TABLE << 60) | (uint64_t)tbl;
            return p + 1;
        }
        while (1) {
            TomlKeySeg segs[64];
            int nseg = 0;
            p = toml_parse_key_path(doc, p, end, segs, &nseg);
            if (!p) return NULL;
            p = toml_skip_ws(p, end);
            if (p >= end || *p != '=') return NULL;
            p = toml_skip_ws(p + 1, end);
            uint32_t parent = toml_resolve_parent(doc, tbl, segs, nseg - 1, 0);
            if (parent == 0) return NULL;
            const TomlKeySeg *last = &segs[nseg - 1];
            const char *kp = toml_seg_ptr(doc, last);
            uint32_t steps = 0;
            if (cfg_table_find(doc, parent, kp, last->len, &steps) != 0) return NULL; /* duplicate key */
            uint64_t vv = 0;
            p = toml_parse_value(doc, p, end, &vv, depth + 1);
            if (!p) return NULL;
            uint32_t child;
            uint32_t vk = (uint32_t)(vv >> 60);
            if (vk == CFG_ARRAY || vk == CFG_TABLE) {
                child = (uint32_t)(vv & 0x0FFFFFFFULL);
            } else {
                child = cfg_alloc_node(doc, vv);
            }
            cfg_node_set_key(doc, child, last->off, last->len, last->in_arena);
            cfg_table_append_indexed(doc, parent, child, kp, last->len, steps);
            p = toml_skip_ws(p, end);
            if (p >= end) return NULL;
            if (*p == ',') { p = toml_skip_ws(p + 1, end); continue; }
            if (*p == '}') { p++; break; }
            return NULL;
        }
        *out_val = ((uint64_t)CFG_TABLE << 60) | (uint64_t)tbl;
        return p;
    }
    return toml_parse_scalar(doc, p, end, out_val);
}

GraceCfgDoc *grace_toml_parse(const char *s) {
    if (!s) s = "";
    size_t len = strlen(s);
    /* Strip UTF-8 BOM if present */
    if (len >= 3 && (uint8_t)s[0] == 0xEF && (uint8_t)s[1] == 0xBB && (uint8_t)s[2] == 0xBF) {
        s += 3; len -= 3;
    }
    GraceCfgDoc *doc = cfg_doc_create(s, len);
    uint32_t root = cfg_alloc_node(doc, cfg_pack_cont(CFG_TABLE, 0, 0, 0));
    uint32_t cur_tbl = root;
    const char *p = s;
    const char *end = s + len;

    while (1) {
        p = toml_skip_ws_nl_comments(p, end);
        if (p >= end) { doc->valid = 1; return doc; }

        if (*p == '[') {
            int is_aot = 0;
            p++;
            if (p < end && *p == '[') { is_aot = 1; p++; }
            TomlKeySeg segs[64];
            int nseg = 0;
            p = toml_parse_key_path(doc, p, end, segs, &nseg);
            if (!p) return doc;
            p = toml_skip_ws(p, end);
            if (p >= end || *p != ']') return doc;
            p++;
            if (is_aot) {
                if (p >= end || *p != ']') return doc;
                p++;
            }
            int ok = 0;
            p = toml_skip_line_end(p, end, &ok);
            if (!ok) return doc;

            uint32_t parent = toml_resolve_parent(doc, root, segs, nseg - 1, 1);
            if (parent == 0) return doc;
            const TomlKeySeg *last = &segs[nseg - 1];
            const char *kp = toml_seg_ptr(doc, last);
            uint32_t steps = 0;
            uint32_t hit = cfg_table_find(doc, parent, kp, last->len, &steps);
            if (is_aot) {
                uint32_t arr = hit;
                if (arr == 0) {
                    arr = cfg_alloc_node(doc, cfg_pack_cont(CFG_ARRAY, 0, 0, CFG_FLAG_AOT));
                    cfg_node_set_key(doc, arr, last->off, last->len, last->in_arena);
                    cfg_table_append_indexed(doc, parent, arr, kp, last->len, steps);
                } else if (cfg_kind(&doc->nodes[arr]) != CFG_ARRAY || (cfg_flags(&doc->nodes[arr]) & CFG_FLAG_AOT) == 0) {
                    return doc;
                }
                uint32_t elem_tbl = cfg_alloc_node(doc, cfg_pack_cont(CFG_TABLE, 0, 0, CFG_FLAG_EXPLICIT));
                cfg_container_append(doc, arr, elem_tbl);
                cur_tbl = elem_tbl;
            } else {
                if (hit != 0) {
                    if (cfg_kind(&doc->nodes[hit]) != CFG_TABLE) return doc;
                    uint32_t fl = cfg_flags(&doc->nodes[hit]);
                    if ((fl & (CFG_FLAG_EXPLICIT | CFG_FLAG_INLINE)) != 0) return doc; /* duplicate [table] */
                    cfg_add_flags(&doc->nodes[hit], CFG_FLAG_EXPLICIT);
                    cur_tbl = hit;
                } else {
                    uint32_t nt = cfg_alloc_node(doc, cfg_pack_cont(CFG_TABLE, 0, 0, CFG_FLAG_EXPLICIT));
                    cfg_node_set_key(doc, nt, last->off, last->len, last->in_arena);
                    cfg_table_append_indexed(doc, parent, nt, kp, last->len, steps);
                    cur_tbl = nt;
                }
            }
            continue;
        }

        /* Fast path for simple bare key `key = value` (99% of TOML lines: skips segs[64] + dotted walk!) */
        if (__builtin_expect(TOML_BARE[(uint8_t)*p], 1)) {
            const char *kst = p++;
            while (p < end && TOML_BARE[(uint8_t)*p]) p++;
            uint32_t klen = (uint32_t)(p - kst);
            const char *after_k = toml_skip_ws(p, end);
            if (__builtin_expect(after_k < end && *after_k == '=', 1)) {
                p = toml_skip_ws(after_k + 1, end);
                uint32_t steps = 0;
                if (__builtin_expect(cfg_table_has_dup(doc, cur_tbl, kst, klen, &steps) != 0, 0)) return doc;
                uint64_t vv = 0;
                p = toml_parse_value(doc, p, end, &vv, 0);
                if (__builtin_expect(!p, 0)) return doc;
                uint32_t child;
                uint32_t vk = (uint32_t)(vv >> 60);
                if (vk == CFG_ARRAY || vk == CFG_TABLE) {
                    child = (uint32_t)(vv & 0x0FFFFFFFULL);
                } else {
                    child = cfg_alloc_node(doc, vv);
                }
                cfg_node_set_key(doc, child, (uint32_t)(kst - s), klen, 0);
                cfg_table_append_indexed(doc, cur_tbl, child, kst, klen, steps);
                if (__builtin_expect(p < end && *p == '\n', 1)) { p++; continue; }
                int ok = 0;
                p = toml_skip_line_end(p, end, &ok);
                if (!ok) return doc;
                continue;
            }
            p = kst; /* Rewind for dotted key `a.b = ...` */
        }

        /* General dotted/quoted Key = Value assignment */
        TomlKeySeg segs[64];
        int nseg = 0;
        p = toml_parse_key_path(doc, p, end, segs, &nseg);
        if (!p) return doc;
        p = toml_skip_ws(p, end);
        if (p >= end || *p != '=') return doc;
        p = toml_skip_ws(p + 1, end);

        uint32_t parent = toml_resolve_parent(doc, cur_tbl, segs, nseg - 1, 0);
        if (parent == 0) return doc;
        const TomlKeySeg *last = &segs[nseg - 1];
        const char *kp = toml_seg_ptr(doc, last);
        uint32_t steps = 0;
        if (cfg_table_has_dup(doc, parent, kp, last->len, &steps) != 0) return doc; /* duplicate key */

        uint64_t vv = 0;
        p = toml_parse_value(doc, p, end, &vv, 0);
        if (!p) return doc;
        uint32_t child;
        uint32_t vk = (uint32_t)(vv >> 60);
        if (vk == CFG_ARRAY || vk == CFG_TABLE) {
            child = (uint32_t)(vv & 0x0FFFFFFFULL);
        } else {
            child = cfg_alloc_node(doc, vv);
        }
        cfg_node_set_key(doc, child, last->off, last->len, last->in_arena);
        cfg_table_append_indexed(doc, parent, child, kp, last->len, steps);

        int ok = 0;
        p = toml_skip_line_end(p, end, &ok);
        if (!ok) return doc;
    }
}

/* ============================================================================
 * PART 2: YAML 1.2 CORE SCHEMA SIMD ZERO-COPY PARSER (`std.yaml`)
 * ============================================================================ */

typedef struct {
    const char *name;
    uint32_t len;
    uint32_t node;
} YamlAnchor;

typedef struct {
    GraceCfgDoc *doc;
    YamlAnchor *anchors;
    uint32_t anch_count;
    uint32_t anch_cap;
    int error;
} YamlCtx;

static void yaml_reg_anchor(YamlCtx *ctx, const char *name, uint32_t len, uint32_t node) {
    for (uint32_t i = 0; i < ctx->anch_count; i++) {
        if (ctx->anchors[i].len == len && memcmp(ctx->anchors[i].name, name, len) == 0) {
            ctx->anchors[i].node = node;
            return;
        }
    }
    if (ctx->anch_count >= ctx->anch_cap) {
        uint32_t ncap = ctx->anch_cap == 0 ? 16u : ctx->anch_cap * 2u;
        YamlAnchor *na = (YamlAnchor *)realloc(ctx->anchors, (size_t)ncap * sizeof(YamlAnchor));
        if (!na) grace_trap("oom", "failed to grow YAML anchor table");
        ctx->anchors = na;
        ctx->anch_cap = ncap;
    }
    ctx->anchors[ctx->anch_count].name = name;
    ctx->anchors[ctx->anch_count].len = len;
    ctx->anchors[ctx->anch_count].node = node;
    ctx->anch_count++;
}

static uint32_t yaml_find_anchor(const YamlCtx *ctx, const char *name, uint32_t len) {
    for (uint32_t i = 0; i < ctx->anch_count; i++) {
        if (ctx->anchors[i].len == len && memcmp(ctx->anchors[i].name, name, len) == 0) {
            return ctx->anchors[i].node;
        }
    }
    return 0;
}

static uint32_t yaml_clone_node(GraceCfgDoc *doc, uint32_t src_id, int depth) {
    if (src_id == 0 || src_id >= doc->count || depth > 64) {
        return cfg_alloc_node(doc, (uint64_t)CFG_NULL << 60);
    }
    uint64_t sv = doc->nodes[src_id].val;
    uint32_t k = (uint32_t)(sv >> 60);
    if (k != CFG_TABLE && k != CFG_ARRAY) {
        return cfg_alloc_node(doc, sv);
    }
    uint32_t dst = cfg_alloc_node(doc, cfg_pack_cont(k, 0, 0, 0));
    uint32_t cur = cfg_first(&doc->nodes[src_id]);
    while (cur != 0) {
        uint32_t cl = yaml_clone_node(doc, cur, depth + 1);
        if (k == CFG_TABLE) {
            /* Copy key metadata from src child */
            doc->nodes[cl].meta = (doc->nodes[cl].meta & 0xFFFFFFF000000000ULL) |
                                  (doc->nodes[cur].meta & 0x0000000FFFFFFFFFULL);
        }
        cfg_container_append(doc, dst, cl);
        cur = cfg_next(&doc->nodes[cur]);
    }
    return dst;
}

static void yaml_merge_into_table(GraceCfgDoc *doc, uint32_t dst_tbl, uint32_t src_tbl) {
    if (src_tbl == 0 || cfg_kind(&doc->nodes[src_tbl]) != CFG_TABLE) return;
    uint32_t cur = cfg_first(&doc->nodes[src_tbl]);
    while (cur != 0) {
        uint32_t kl = 0;
        const char *kp = cfg_node_key_ptr(doc, &doc->nodes[cur], &kl);
        if (cfg_table_find(doc, dst_tbl, kp, kl, NULL) == 0) {
            uint32_t cl = yaml_clone_node(doc, cur, 0);
            doc->nodes[cl].meta = (doc->nodes[cl].meta & 0xFFFFFFF000000000ULL) |
                                  (doc->nodes[cur].meta & 0x0000000FFFFFFFFFULL);
            cfg_container_append(doc, dst_tbl, cl);
        }
        cur = cfg_next(&doc->nodes[cur]);
    }
}

/* YAML 1.2 Core Schema plain scalar typing */
static uint64_t yaml_type_plain_scalar(GraceCfgDoc *doc, const char *s, size_t len) {
    if (len == 0) return ((uint64_t)CFG_NULL << 60);
    char c0 = s[0];
    if (len == 1 && c0 == '~') return ((uint64_t)CFG_NULL << 60);
    if (len == 4) {
        if (memcmp(s, "null", 4) == 0 || memcmp(s, "Null", 4) == 0 || memcmp(s, "NULL", 4) == 0)
            return ((uint64_t)CFG_NULL << 60);
        if (memcmp(s, "true", 4) == 0 || memcmp(s, "True", 4) == 0 || memcmp(s, "TRUE", 4) == 0)
            return ((uint64_t)CFG_BOOL << 60) | 1ULL;
        if (memcmp(s, ".inf", 4) == 0 || memcmp(s, ".Inf", 4) == 0 || memcmp(s, ".INF", 4) == 0)
            return cfg_pack_float(doc, __builtin_inf());
        if (memcmp(s, ".nan", 4) == 0 || memcmp(s, ".NaN", 4) == 0 || memcmp(s, ".NAN", 4) == 0)
            return cfg_pack_float(doc, __builtin_nan(""));
    } else if (len == 5) {
        if (memcmp(s, "false", 5) == 0 || memcmp(s, "False", 5) == 0 || memcmp(s, "FALSE", 5) == 0)
            return ((uint64_t)CFG_BOOL << 60);
        if (memcmp(s, "+.inf", 5) == 0 || memcmp(s, "+.Inf", 5) == 0 || memcmp(s, "+.INF", 5) == 0)
            return cfg_pack_float(doc, __builtin_inf());
        if (memcmp(s, "-.inf", 5) == 0 || memcmp(s, "-.Inf", 5) == 0 || memcmp(s, "-.INF", 5) == 0)
            return cfg_pack_float(doc, -__builtin_inf());
    }

    /* Fast integer / float check (only enter if first char can start a number) */
    if ((c0 >= '0' && c0 <= '9') || c0 == '-' || c0 == '+' || c0 == '.') {
        /* 0x hex / 0o octal */
        if (len >= 3 && c0 == '0' && (s[1] == 'x' || s[1] == 'o')) {
            uint64_t base = (s[1] == 'x') ? 16ULL : 8ULL;
            uint64_t uv = 0;
            int ok = 1;
            for (size_t i = 2; i < len; i++) {
                int d = hex_nibble((uint8_t)s[i]);
                if (d < 0 || (uint64_t)d >= base) { ok = 0; break; }
                uv = uv * base + (uint64_t)d;
            }
            if (ok) return cfg_pack_int(doc, (int64_t)uv);
        }
        size_t i = (c0 == '-' || c0 == '+') ? 1 : 0;
        int neg = (c0 == '-');
        if (i < len && s[i] >= '0' && s[i] <= '9') {
            uint64_t uv = 0;
            size_t k = i;
            int pure_int = 1;
            for (; k < len; k++) {
                if (s[k] >= '0' && s[k] <= '9') {
                    if (uv > 922337203685477580ULL) { pure_int = 0; break; }
                    uv = uv * 10ULL + (uint64_t)(s[k] - '0');
                } else {
                    pure_int = 0;
                    break;
                }
            }
            if (pure_int) {
                return cfg_pack_int(doc, neg ? -(int64_t)uv : (int64_t)uv);
            }
        }
        double dv = 0.0;
        if (cfg_parse_f64_slice(s, len, 0, &dv)) {
            return cfg_pack_float(doc, dv);
        }
    }

    return cfg_pack_str(CFG_STR, (uint32_t)(s - doc->src), (uint32_t)len, 0, CFG_STYLE_PLAIN);
}

static inline const char *yaml_skip_hws(const char *p, const char *end) {
    while (p < end && (*p == ' ' || *p == '\t')) p++;
    return p;
}

static inline const char *yaml_skip_flow_ws(const char *p, const char *end) {
    while (p < end) {
        char c = *p;
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') { p++; continue; }
        if (c == '#') { p = cfg_scan_eol(p + 1, end); continue; }
        break;
    }
    return p;
}

static const char *yaml_parse_dq_str(GraceCfgDoc *doc, const char *p, const char *end, uint64_t *out_val) {
    p++; /* skip '"' */
    const char *st = p;
    int has_esc = 0;
    while (p < end) {
        p = cfg_scan_dq(p, end);
        if (p >= end) return NULL;
        uint8_t c = (uint8_t)*p;
        if (__builtin_expect(c == '"', 1)) {
            uint32_t kind = has_esc ? CFG_STR_ESC : CFG_STR;
            *out_val = cfg_pack_str(kind, (uint32_t)(st - doc->src), (uint32_t)(p - st), 0, CFG_STYLE_DQ);
            return p + 1;
        }
        if (c == '\\') {
            has_esc = 1;
            p++;
            if (p >= end) return NULL;
            p++;
            continue;
        }
        p++;
    }
    return NULL;
}

static const char *yaml_parse_sq_str(GraceCfgDoc *doc, const char *p, const char *end, uint64_t *out_val) {
    p++; /* skip '\'' */
    const char *st = p;
    int has_esc = 0;
    while (p < end) {
        p = cfg_scan_sq(p, end);
        if (p >= end) return NULL;
        if (*p == '\'') {
            if (p + 1 < end && p[1] == '\'') {
                has_esc = 1;
                p += 2;
                continue;
            }
            uint32_t kind = has_esc ? CFG_STR_ESC : CFG_STR;
            *out_val = cfg_pack_str(kind, (uint32_t)(st - doc->src), (uint32_t)(p - st), 0, CFG_STYLE_SQ_YAML);
            return p + 1;
        }
        p++;
    }
    return NULL;
}

static const char *yaml_parse_flow(YamlCtx *ctx, const char *p, const char *end, uint32_t *out_nid, int depth);

static const char *yaml_parse_flow_scalar(GraceCfgDoc *doc, const char *p, const char *end,
                                          int stop_colon, uint64_t *out_val) {
    if (p < end && *p == '"') return yaml_parse_dq_str(doc, p, end, out_val);
    if (p < end && *p == '\'') return yaml_parse_sq_str(doc, p, end, out_val);
    const char *st = p;
    while (p < end) {
        char c = *p;
        if (c == ',' || c == ']' || c == '}' || c == '\n' || c == '\r') break;
        if (c == '#' && p > st && (p[-1] == ' ' || p[-1] == '\t')) break;
        if (stop_colon && c == ':') {
            if (p + 1 >= end || p[1] == ' ' || p[1] == '\t' || p[1] == '\n' || p[1] == '\r' ||
                p[1] == ',' || p[1] == ']' || p[1] == '}') break;
        }
        p++;
    }
    const char *e = p;
    while (e > st && (e[-1] == ' ' || e[-1] == '\t')) e--;
    *out_val = yaml_type_plain_scalar(doc, st, (size_t)(e - st));
    return p;
}

static const char *yaml_parse_flow(YamlCtx *ctx, const char *p, const char *end, uint32_t *out_nid, int depth) {
    GraceCfgDoc *doc = ctx->doc;
    if (depth > 128) return NULL;
    p = yaml_skip_flow_ws(p, end);
    if (p >= end) return NULL;

    /* Optional &anchor */
    const char *anch = NULL;
    uint32_t anch_len = 0;
    if (*p == '&') {
        p++;
        anch = p;
        while (p < end && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r' && *p != ',' && *p != ']' && *p != '}') p++;
        anch_len = (uint32_t)(p - anch);
        p = yaml_skip_flow_ws(p, end);
        if (p >= end) return NULL;
    }
    if (*p == '*') {
        p++;
        const char *al = p;
        while (p < end && *p != ' ' && *p != '\t' && *p != '\n' && *p != '\r' && *p != ',' && *p != ']' && *p != '}') p++;
        uint32_t ref = yaml_find_anchor(ctx, al, (uint32_t)(p - al));
        *out_nid = yaml_clone_node(doc, ref, 0);
        return p;
    }
    if (*p == '[') {
        p++;
        uint32_t arr = cfg_alloc_node(doc, cfg_pack_cont(CFG_ARRAY, 0, 0, 0));
        if (anch) yaml_reg_anchor(ctx, anch, anch_len, arr);
        while (1) {
            p = yaml_skip_flow_ws(p, end);
            if (p >= end) return NULL;
            if (*p == ']') { p++; break; }
            uint32_t child = 0;
            p = yaml_parse_flow(ctx, p, end, &child, depth + 1);
            if (!p) return NULL;
            cfg_container_append(doc, arr, child);
            p = yaml_skip_flow_ws(p, end);
            if (p >= end) return NULL;
            if (*p == ',') { p++; continue; }
            if (*p == ']') { p++; break; }
            return NULL;
        }
        *out_nid = arr;
        return p;
    }
    if (*p == '{') {
        p++;
        uint32_t tbl = cfg_alloc_node(doc, cfg_pack_cont(CFG_TABLE, 0, 0, 0));
        if (anch) yaml_reg_anchor(ctx, anch, anch_len, tbl);
        while (1) {
            p = yaml_skip_flow_ws(p, end);
            if (p >= end) return NULL;
            if (*p == '}') { p++; break; }
            uint64_t kv = 0;
            const char *kst = p;
            p = yaml_parse_flow_scalar(doc, p, end, 1, &kv);
            if (!p) return NULL;
            uint32_t k_off = 0, k_len = 0;
            uint8_t k_arena = 0;
            uint32_t kk = (uint32_t)(kv >> 60);
            if (kk == CFG_STR) {
                k_off = (uint32_t)(kv & 0x0FFFFFFFULL);
                k_len = (uint32_t)((kv >> 28) & 0x0FFFFFFFULL);
            } else if (kk == CFG_STR_ESC) {
                uint32_t roff = (uint32_t)(kv & 0x0FFFFFFFULL);
                uint32_t rlen = (uint32_t)((kv >> 28) & 0x0FFFFFFFULL);
                uint32_t style = (uint32_t)((kv >> 57) & 7ULL);
                uint32_t aoff = cfg_arena_alloc(doc, rlen + 1u);
                size_t ul = cfg_unescape_buf(doc->src + roff, rlen, style, doc->arena + aoff);
                doc->arena_len = aoff + (uint32_t)ul;
                k_off = aoff; k_len = (uint32_t)ul; k_arena = 1;
            } else {
                const char *ke = p;
                while (ke > kst && (ke[-1] == ' ' || ke[-1] == '\t')) ke--;
                k_off = (uint32_t)(kst - doc->src);
                k_len = (uint32_t)(ke - kst);
            }
            p = yaml_skip_flow_ws(p, end);
            uint32_t val_nid = 0;
            if (p < end && *p == ':') {
                p = yaml_skip_flow_ws(p + 1, end);
                if (p < end && (*p == ',' || *p == '}')) {
                    val_nid = cfg_alloc_node(doc, (uint64_t)CFG_NULL << 60);
                } else {
                    p = yaml_parse_flow(ctx, p, end, &val_nid, depth + 1);
                    if (!p) return NULL;
                }
            } else {
                val_nid = cfg_alloc_node(doc, (uint64_t)CFG_NULL << 60);
            }
            cfg_node_set_key(doc, val_nid, k_off, k_len, k_arena);
            cfg_container_append(doc, tbl, val_nid);
            p = yaml_skip_flow_ws(p, end);
            if (p >= end) return NULL;
            if (*p == ',') { p++; continue; }
            if (*p == '}') { p++; break; }
            return NULL;
        }
        *out_nid = tbl;
        return p;
    }
    uint64_t sv = 0;
    p = yaml_parse_flow_scalar(doc, p, end, 0, &sv);
    if (!p) return NULL;
    uint32_t nid = cfg_alloc_node(doc, sv);
    if (anch) yaml_reg_anchor(ctx, anch, anch_len, nid);
    *out_nid = nid;
    return p;
}

/* Parse YAML literal (|) or folded (>) block scalar into doc->arena */
static const char *yaml_parse_block_scalar(GraceCfgDoc *doc, const char *p, const char *end,
                                           int parent_indent, uint64_t *out_val) {
    int folded = (*p == '>');
    p++;
    int chomp = 0; /* 0 = clip, -1 = strip, 1 = keep */
    int explicit_indent = 0;
    while (p < end && *p != '\n' && *p != '\r' && *p != '#' && *p != ' ' && *p != '\t') {
        if (*p == '-') chomp = -1;
        else if (*p == '+') chomp = 1;
        else if (*p >= '1' && *p <= '9') explicit_indent = *p - '0';
        else return NULL;
        p++;
    }
    p = yaml_skip_hws(p, end);
    if (p < end && *p == '#') p = cfg_scan_eol(p + 1, end);
    if (p < end) {
        if (*p == '\r') { p++; if (p < end && *p == '\n') p++; }
        else if (*p == '\n') p++;
        else return NULL;
    }

    int block_indent = explicit_indent > 0 ? (parent_indent + explicit_indent) : -1;
    uint32_t cap = 128u;
    uint32_t len = 0;
    char *tmp = (char *)malloc(cap);
    if (!tmp) grace_trap("oom", "failed to allocate YAML block buffer");
    int trailing_nls = 0;
    int prev_was_normal = 0;
    int pending_blank_nls = 0;

    while (p < end) {
        const char *ls = p;
        int ind = 0;
        while (p < end && *p == ' ') { ind++; p++; }
        const char *le = cfg_scan_eol(p, end);
        const char *next_p = le;
        if (next_p < end) {
            if (*next_p == '\r') { next_p++; if (next_p < end && *next_p == '\n') next_p++; }
            else if (*next_p == '\n') next_p++;
        }

        if (p == le) {
            /* Blank line */
            if (block_indent < 0 || ind <= block_indent) {
                trailing_nls++;
                pending_blank_nls++;
            } else {
                /* Line with extra spaces beyond block_indent */
                size_t extra = (size_t)(ind - block_indent);
                if (len + extra + 2u > cap) { cap = (cap + (uint32_t)extra + 64u) * 2u; tmp = (char *)realloc(tmp, cap); }
                if (len > 0 && pending_blank_nls > 0) {
                    for (int b = 0; b < pending_blank_nls; b++) tmp[len++] = '\n';
                }
                pending_blank_nls = 0;
                trailing_nls = 0;
                memset(tmp + len, ' ', extra);
                len += (uint32_t)extra;
                tmp[len++] = '\n';
                prev_was_normal = 0;
            }
            p = next_p;
            continue;
        }

        if (block_indent < 0) {
            if (ind <= parent_indent) { p = ls; break; }
            block_indent = ind;
        } else if (ind < block_indent) {
            p = ls;
            break;
        }

        const char *content = ls + block_indent;
        size_t clen = (size_t)(le - content);
        int is_more_indented = (ind > block_indent);

        if (len + clen + (size_t)pending_blank_nls + 4u > cap) {
            cap = (cap + (uint32_t)clen + (uint32_t)pending_blank_nls + 64u) * 2u;
            tmp = (char *)realloc(tmp, cap);
        }
        if (len > 0) {
            if (!folded) {
                tmp[len++] = '\n';
                for (int b = 0; b < pending_blank_nls; b++) tmp[len++] = '\n';
            } else {
                if (pending_blank_nls > 0) {
                    for (int b = 0; b < pending_blank_nls; b++) tmp[len++] = '\n';
                    if (is_more_indented || !prev_was_normal) tmp[len++] = '\n';
                } else if (prev_was_normal && !is_more_indented) {
                    tmp[len++] = ' ';
                } else {
                    tmp[len++] = '\n';
                }
            }
        } else if (pending_blank_nls > 0) {
            for (int b = 0; b < pending_blank_nls; b++) tmp[len++] = '\n';
        }
        pending_blank_nls = 0;
        trailing_nls = 0;
        memcpy(tmp + len, content, clen);
        len += (uint32_t)clen;
        prev_was_normal = !is_more_indented;
        p = next_p;
    }

    if (len > 0 || chomp == 1) {
        if (chomp == 0 && len > 0) {
            if (len + 1u > cap) { cap += 4u; tmp = (char *)realloc(tmp, cap); }
            tmp[len++] = '\n';
        } else if (chomp == 1) {
            uint32_t add = (uint32_t)(trailing_nls + (len > 0 ? 1 : 0));
            if (len + add > cap) { cap += add + 4u; tmp = (char *)realloc(tmp, cap); }
            for (uint32_t k = 0; k < add; k++) tmp[len++] = '\n';
        }
    }

    uint32_t aoff = cfg_arena_alloc(doc, len);
    if (len > 0) memcpy(doc->arena + aoff, tmp, len);
    free(tmp);
    *out_val = cfg_pack_str(CFG_STR, aoff, len, 1, CFG_STYLE_PLAIN);
    return p;
}

/* Detect if a YAML block line (starting at p) contains a mapping ':' key separator */
static const char *yaml_find_map_colon(const char *p, const char *le) {
    if (p >= le) return NULL;
    if (*p == '"' || *p == '\'') {
        char q = *p++;
        while (p < le) {
            if (q == '"' && *p == '\\') { p += 2; continue; }
            if (q == '\'' && *p == '\'' && p + 1 < le && p[1] == '\'') { p += 2; continue; }
            if (*p == q) {
                p++;
                while (p < le && (*p == ' ' || *p == '\t')) p++;
                if (p < le && *p == ':' && (p + 1 >= le || p[1] == ' ' || p[1] == '\t')) return p;
                return NULL;
            }
            p++;
        }
        return NULL;
    }
    const char *cur = p;
    while (cur < le) {
        cur = cfg_scan_yaml_line(cur, le);
        if (cur >= le) return NULL;
        if (*cur == '#') {
            if (cur > p && (cur[-1] == ' ' || cur[-1] == '\t')) return NULL;
            cur++;
            continue;
        }
        if (*cur == ':') {
            if (cur + 1 >= le || cur[1] == ' ' || cur[1] == '\t') return cur;
            cur++;
            continue;
        }
        return NULL;
    }
    return NULL;
}

static inline const char *yaml_strip_inline_comment(const char *st, const char *le) {
    const char *cur = st;
    while (cur < le) {
        cur = cfg_scan_yaml_line(cur, le);
        if (cur >= le) break;
        if (*cur == '#' && (cur == st || cur[-1] == ' ' || cur[-1] == '\t')) {
            le = cur;
            break;
        }
        cur++;
    }
    while (le > st && (le[-1] == ' ' || le[-1] == '\t')) le--;
    return le;
}

GraceCfgDoc *grace_yaml_parse(const char *s) {
    if (!s) s = "";
    size_t len = strlen(s);
    if (len >= 3 && (uint8_t)s[0] == 0xEF && (uint8_t)s[1] == 0xBB && (uint8_t)s[2] == 0xBF) {
        s += 3; len -= 3;
    }
    GraceCfgDoc *doc = cfg_doc_create(s, len);
    uint32_t root = cfg_alloc_node(doc, (uint64_t)CFG_NULL << 60);
    YamlCtx ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.doc = doc;

    struct { uint32_t node; int32_t indent; uint8_t kind; } stk[256];
    int sp = 0;
    uint32_t pending_node = root;
    int32_t pending_indent = -1;
    int have_root = 0;

    const char *p = s;
    const char *end = s + len;

    while (p < end) {
        const char *ls = p;
        int32_t indent = 0;
        while (p < end && *p == ' ') { indent++; p++; }
        if (p < end && *p == '\t') {
            /* YAML forbids tab for block indentation unless blank/comment line */
            const char *tp = yaml_skip_hws(p, end);
            if (tp < end && *tp != '\n' && *tp != '\r' && *tp != '#') goto fail;
            p = tp;
        }
        if (p >= end) break;
        if (*p == '\n') { p++; continue; }
        if (*p == '\r') { p++; if (p < end && *p == '\n') p++; continue; }
        if (*p == '#') {
            p = cfg_scan_eol(p + 1, end);
            if (p < end && *p == '\r') p++;
            if (p < end && *p == '\n') p++;
            continue;
        }

        /* Document directives & markers at column 0 */
        if (indent == 0) {
            if (*p == '%' && !have_root) {
                p = cfg_scan_eol(p + 1, end);
                if (p < end && *p == '\r') p++;
                if (p < end && *p == '\n') p++;
                continue;
            }
            if (p + 3 <= end && memcmp(p, "---", 3) == 0 &&
                (p + 3 == end || p[3] == ' ' || p[3] == '\t' || p[3] == '\n' || p[3] == '\r')) {
                if (have_root) break; /* Stop at second document in multi-doc stream */
                p = yaml_skip_hws(p + 3, end);
                if (p < end && *p != '\n' && *p != '\r' && *p != '#') {
                    /* Inline root value after `--- ` */
                    if (*p == '{' || *p == '[') {
                        uint32_t fn = 0;
                        p = yaml_parse_flow(&ctx, p, end, &fn, 0);
                        if (!p) goto fail;
                        doc->nodes[root].val = doc->nodes[fn].val;
                        have_root = 1;
                    } else {
                        const char *le = cfg_scan_eol(p, end);
                        const char *ve = yaml_strip_inline_comment(p, le);
                        if (*p == '"') { if (!yaml_parse_dq_str(doc, p, le, &doc->nodes[root].val)) goto fail; }
                        else if (*p == '\'') { if (!yaml_parse_sq_str(doc, p, le, &doc->nodes[root].val)) goto fail; }
                        else { doc->nodes[root].val = yaml_type_plain_scalar(doc, p, (size_t)(ve - p)); }
                        have_root = 1;
                        p = le;
                    }
                    if (p < end && *p == '\r') p++;
                    if (p < end && *p == '\n') p++;
                    continue;
                }
                p = cfg_scan_eol(p, end);
                if (p < end && *p == '\r') p++;
                if (p < end && *p == '\n') p++;
                continue;
            }
            if (p + 3 <= end && memcmp(p, "...", 3) == 0 &&
                (p + 3 == end || p[3] == ' ' || p[3] == '\t' || p[3] == '\n' || p[3] == '\r')) {
                break; /* End of YAML document */
            }
        }

        /* ULTRA-FAST FUSED SINGLE-PASS BLOCK MAPPING LINE (`  key: value\n`, 85%+ of YAML lines!)
         * Avoids pre-scanning to EOL + re-scanning for colon + re-scanning for comments! */
        if (__builtin_expect(have_root && sp > 0 && stk[sp - 1].kind == CFG_TABLE &&
                             indent == stk[sp - 1].indent && pending_node == 0 &&
                             *p != '-' && *p != '"' && *p != '\'' && *p != '{' && *p != '[' &&
                             *p != '|' && *p != '>' && *p != '<', 1)) {
            const char *colon = cfg_scan_yaml_line(p, end);
            if (__builtin_expect(colon < end && *colon == ':' &&
                                 (colon + 1 >= end || colon[1] == ' ' || colon[1] == '\t' ||
                                  colon[1] == '\n' || colon[1] == '\r'), 1)) {
                const char *ke = colon;
                while (ke > p && (ke[-1] == ' ' || ke[-1] == '\t')) ke--;
                uint32_t k_off = (uint32_t)(p - s);
                uint32_t k_len = (uint32_t)(ke - p);
                uint32_t tbl_node = stk[sp - 1].node;
                const char *vp = colon + 1;
                while (vp < end && (*vp == ' ' || *vp == '\t')) vp++;
                if (__builtin_expect(vp < end && *vp != '\n' && *vp != '\r' && *vp != '#' &&
                                     *vp != '&' && *vp != '*' && *vp != '|' && *vp != '>', 1)) {
                    if (*vp == '"') {
                        uint64_t sv = 0;
                        const char *after = yaml_parse_dq_str(doc, vp, end, &sv);
                        if (__builtin_expect(after != NULL, 1)) {
                            uint32_t child = cfg_alloc_node(doc, sv);
                            cfg_node_set_key(doc, child, k_off, k_len, 0);
                            cfg_container_append(doc, tbl_node, child);
                            p = after;
                            while (p < end && (*p == ' ' || *p == '\t')) p++;
                            if (p < end && *p == '#') p = cfg_scan_eol(p + 1, end);
                            if (p < end && *p == '\r') p++;
                            if (p < end && *p == '\n') p++;
                            continue;
                        }
                    } else if (*vp == '[' || *vp == '{') {
                        uint32_t fn = 0;
                        const char *after = yaml_parse_flow(&ctx, vp, end, &fn, 0);
                        if (__builtin_expect(after != NULL, 1)) {
                            cfg_node_set_key(doc, fn, k_off, k_len, 0);
                            cfg_container_append(doc, tbl_node, fn);
                            p = after;
                            while (p < end && (*p == ' ' || *p == '\t')) p++;
                            if (p < end && *p == '#') p = cfg_scan_eol(p + 1, end);
                            if (p < end && *p == '\r') p++;
                            if (p < end && *p == '\n') p++;
                            continue;
                        }
                    } else if (*vp != '\'') {
                        /* Single-pass inline positive integer fast path */
                        unsigned char c0 = (unsigned char)*vp;
                        if (c0 >= '1' && c0 <= '9') {
                            uint64_t uv = (uint64_t)(c0 - '0');
                            const char *q = vp + 1;
                            int digs = 1;
                            while (q < end && (unsigned char)(*q - '0') <= 9u && digs < 18) {
                                uv = uv * 10ULL + (uint64_t)(*q - '0');
                                q++; digs++;
                            }
                            if (__builtin_expect(q < end && *q == '\n', 1)) {
                                uint32_t child = cfg_alloc_node(doc, ((uint64_t)CFG_INT << 60) | (uv & 0x07FFFFFFFFFFFFFFULL));
                                cfg_node_set_key(doc, child, k_off, k_len, 0);
                                cfg_container_append(doc, tbl_node, child);
                                p = q + 1;
                                continue;
                            }
                        }
                        /* Single-pass plain scalar directly to EOL (checking inline # comment) */
                        const char *le2 = cfg_scan_eol(vp, end);
                        const char *ve2 = yaml_strip_inline_comment(vp, le2);
                        uint64_t sv = yaml_type_plain_scalar(doc, vp, (size_t)(ve2 - vp));
                        uint32_t child = cfg_alloc_node(doc, sv);
                        cfg_node_set_key(doc, child, k_off, k_len, 0);
                        cfg_container_append(doc, tbl_node, child);
                        p = le2;
                        if (p < end && *p == '\r') p++;
                        if (p < end && *p == '\n') p++;
                        continue;
                    }
                }
            }
        }

        /* Re-enter loop for inline nested items like `- - x` or `- key: val` */
        int32_t cur_col = indent;
        const char *le = cfg_scan_eol(p, end);
        const char *next_line = le;
        if (next_line < end) {
            if (*next_line == '\r') { next_line++; if (next_line < end && *next_line == '\n') next_line++; }
            else if (*next_line == '\n') next_line++;
        }

    parse_at_col:;
        int is_seq_dash = (*p == '-' && (p + 1 >= le || p[1] == ' ' || p[1] == '\t'));

        /* Unwind container stack to match cur_col */
        while (sp > 0 && cur_col < stk[sp - 1].indent) {
            sp--;
        }
        if (sp > 0 && cur_col == stk[sp - 1].indent && stk[sp - 1].kind == CFG_ARRAY && !is_seq_dash) {
            /* Zero-indented sequence under a mapping key ended! */
            sp--;
        }

        /* Check if pending_node receives this nested line */
        int use_pending = 0;
        if (pending_node != 0) {
            if (cur_col > pending_indent || (cur_col == pending_indent && is_seq_dash)) {
                use_pending = 1;
            } else {
                pending_node = 0;
                pending_indent = -1;
            }
        }

        /* Root-level flow collection or bare scalar */
        if (!have_root && !is_seq_dash && (*p == '{' || *p == '[')) {
            uint32_t fn = 0;
            p = yaml_parse_flow(&ctx, p, end, &fn, 0);
            if (!p) goto fail;
            doc->nodes[root].val = doc->nodes[fn].val;
            have_root = 1;
            p = yaml_skip_hws(p, end);
            if (p < end && *p == '#') p = cfg_scan_eol(p + 1, end);
            if (p < end && *p == '\r') p++;
            if (p < end && *p == '\n') p++;
            continue;
        }

        if (is_seq_dash) {
            uint32_t arr_node = 0;
            if (use_pending) {
                arr_node = pending_node;
                doc->nodes[arr_node].val = cfg_pack_cont(CFG_ARRAY, 0, 0, 0);
                pending_node = 0;
                pending_indent = -1;
                if (sp >= 256) goto fail;
                stk[sp].node = arr_node; stk[sp].indent = cur_col; stk[sp].kind = CFG_ARRAY; sp++;
                have_root = 1;
            } else if (sp > 0 && stk[sp - 1].kind == CFG_ARRAY && stk[sp - 1].indent == cur_col) {
                arr_node = stk[sp - 1].node;
            } else {
                goto fail;
            }

            p++; /* skip '-' */
            p = yaml_skip_hws(p, le);
            int32_t item_col = (int32_t)(p - ls);

            /* Optional &anchor on sequence item */
            const char *anch = NULL;
            uint32_t anch_len = 0;
            if (p < le && *p == '&') {
                p++;
                anch = p;
                while (p < le && *p != ' ' && *p != '\t') p++;
                anch_len = (uint32_t)(p - anch);
                p = yaml_skip_hws(p, le);
                item_col = (int32_t)(p - ls);
            }

            if (p >= le || *p == '#') {
                /* Nested block value starts on next line */
                uint32_t item = cfg_alloc_node(doc, (uint64_t)CFG_NULL << 60);
                if (anch) yaml_reg_anchor(&ctx, anch, anch_len, item);
                cfg_container_append(doc, arr_node, item);
                pending_node = item;
                pending_indent = cur_col;
                p = next_line;
                continue;
            }
            if (*p == '{' || *p == '[') {
                uint32_t fn = 0;
                p = yaml_parse_flow(&ctx, p, end, &fn, 0);
                if (!p) goto fail;
                if (anch) yaml_reg_anchor(&ctx, anch, anch_len, fn);
                cfg_container_append(doc, arr_node, fn);
                p = yaml_skip_hws(p, end);
                if (p < end && *p == '#') p = cfg_scan_eol(p + 1, end);
                if (p < end && *p == '\r') p++;
                if (p < end && *p == '\n') p++;
                continue;
            }
            if (*p == '|' || *p == '>') {
                uint64_t bv = 0;
                p = yaml_parse_block_scalar(doc, p, end, cur_col, &bv);
                if (!p) goto fail;
                uint32_t item = cfg_alloc_node(doc, bv);
                if (anch) yaml_reg_anchor(&ctx, anch, anch_len, item);
                cfg_container_append(doc, arr_node, item);
                continue;
            }
            if (*p == '*') {
                p++;
                const char *al = p;
                while (p < le && *p != ' ' && *p != '\t' && *p != '#') p++;
                uint32_t ref = yaml_find_anchor(&ctx, al, (uint32_t)(p - al));
                uint32_t cl = yaml_clone_node(doc, ref, 0);
                if (anch) yaml_reg_anchor(&ctx, anch, anch_len, cl);
                cfg_container_append(doc, arr_node, cl);
                p = next_line;
                continue;
            }
            /* Compact nested sequence `- - x` or compact nested mapping `- key: val` */
            if ((*p == '-' && (p + 1 >= le || p[1] == ' ' || p[1] == '\t')) || yaml_find_map_colon(p, le) != NULL) {
                uint32_t item = cfg_alloc_node(doc, (uint64_t)CFG_NULL << 60);
                if (anch) yaml_reg_anchor(&ctx, anch, anch_len, item);
                cfg_container_append(doc, arr_node, item);
                pending_node = item;
                pending_indent = cur_col;
                cur_col = item_col;
                goto parse_at_col;
            }
            /* Scalar sequence element */
            uint64_t sv = 0;
            if (*p == '"') {
                if (!yaml_parse_dq_str(doc, p, le, &sv)) goto fail;
            } else if (*p == '\'') {
                if (!yaml_parse_sq_str(doc, p, le, &sv)) goto fail;
            } else {
                const char *ve = yaml_strip_inline_comment(p, le);
                sv = yaml_type_plain_scalar(doc, p, (size_t)(ve - p));
            }
            uint32_t item = cfg_alloc_node(doc, sv);
            if (anch) yaml_reg_anchor(&ctx, anch, anch_len, item);
            cfg_container_append(doc, arr_node, item);
            p = next_line;
            continue;
        }

        /* Block mapping entry: `key: value` */
        const char *colon = yaml_find_map_colon(p, le);
        if (colon != NULL) {
            uint32_t tbl_node = 0;
            if (use_pending) {
                tbl_node = pending_node;
                doc->nodes[tbl_node].val = cfg_pack_cont(CFG_TABLE, 0, 0, 0);
                pending_node = 0;
                pending_indent = -1;
                if (sp >= 256) goto fail;
                stk[sp].node = tbl_node; stk[sp].indent = cur_col; stk[sp].kind = CFG_TABLE; sp++;
                have_root = 1;
            } else if (sp > 0 && stk[sp - 1].kind == CFG_TABLE && stk[sp - 1].indent == cur_col) {
                tbl_node = stk[sp - 1].node;
            } else {
                goto fail;
            }

            /* Extract key slice */
            uint32_t k_off = 0, k_len = 0;
            uint8_t k_arena = 0;
            if (*p == '"' || *p == '\'') {
                uint64_t kv = 0;
                const char *kp_end = (*p == '"') ? yaml_parse_dq_str(doc, p, colon, &kv)
                                                 : yaml_parse_sq_str(doc, p, colon, &kv);
                if (!kp_end) goto fail;
                if ((uint32_t)(kv >> 60) == CFG_STR) {
                    k_off = (uint32_t)(kv & 0x0FFFFFFFULL);
                    k_len = (uint32_t)((kv >> 28) & 0x0FFFFFFFULL);
                } else {
                    uint32_t roff = (uint32_t)(kv & 0x0FFFFFFFULL);
                    uint32_t rlen = (uint32_t)((kv >> 28) & 0x0FFFFFFFULL);
                    uint32_t style = (uint32_t)((kv >> 57) & 7ULL);
                    uint32_t aoff = cfg_arena_alloc(doc, rlen + 1u);
                    size_t ul = cfg_unescape_buf(doc->src + roff, rlen, style, doc->arena + aoff);
                    doc->arena_len = aoff + (uint32_t)ul;
                    k_off = aoff; k_len = (uint32_t)ul; k_arena = 1;
                }
            } else {
                const char *ke = colon;
                while (ke > p && (ke[-1] == ' ' || ke[-1] == '\t')) ke--;
                k_off = (uint32_t)(p - doc->src);
                k_len = (uint32_t)(ke - p);
            }

            int is_merge_key = (!k_arena && k_len == 2 && doc->src[k_off] == '<' && doc->src[k_off + 1] == '<');
            const char *vp = yaml_skip_hws(colon + 1, le);

            /* Optional &anchor on value */
            const char *anch = NULL;
            uint32_t anch_len = 0;
            if (vp < le && *vp == '&') {
                vp++;
                anch = vp;
                while (vp < le && *vp != ' ' && *vp != '\t') vp++;
                anch_len = (uint32_t)(vp - anch);
                vp = yaml_skip_hws(vp, le);
            }

            if (vp >= le || *vp == '#') {
                uint32_t child = cfg_alloc_node(doc, (uint64_t)CFG_NULL << 60);
                cfg_node_set_key(doc, child, k_off, k_len, k_arena);
                cfg_container_append(doc, tbl_node, child);
                if (anch) yaml_reg_anchor(&ctx, anch, anch_len, child);
                pending_node = child;
                pending_indent = cur_col;
                p = next_line;
                continue;
            }
            if (*vp == '{' || *vp == '[') {
                uint32_t fn = 0;
                p = yaml_parse_flow(&ctx, vp, end, &fn, 0);
                if (!p) goto fail;
                if (is_merge_key && cfg_kind(&doc->nodes[fn]) == CFG_ARRAY) {
                    uint32_t c = cfg_first(&doc->nodes[fn]);
                    while (c != 0) {
                        yaml_merge_into_table(doc, tbl_node, c);
                        c = cfg_next(&doc->nodes[c]);
                    }
                } else {
                    if (anch) yaml_reg_anchor(&ctx, anch, anch_len, fn);
                    cfg_node_set_key(doc, fn, k_off, k_len, k_arena);
                    cfg_container_append(doc, tbl_node, fn);
                }
                p = yaml_skip_hws(p, end);
                if (p < end && *p == '#') p = cfg_scan_eol(p + 1, end);
                if (p < end && *p == '\r') p++;
                if (p < end && *p == '\n') p++;
                continue;
            }
            if (*vp == '|' || *vp == '>') {
                uint64_t bv = 0;
                p = yaml_parse_block_scalar(doc, vp, end, cur_col, &bv);
                if (!p) goto fail;
                uint32_t child = cfg_alloc_node(doc, bv);
                if (anch) yaml_reg_anchor(&ctx, anch, anch_len, child);
                cfg_node_set_key(doc, child, k_off, k_len, k_arena);
                cfg_container_append(doc, tbl_node, child);
                continue;
            }
            if (*vp == '*') {
                vp++;
                const char *al = vp;
                while (vp < le && *vp != ' ' && *vp != '\t' && *vp != '#') vp++;
                uint32_t ref = yaml_find_anchor(&ctx, al, (uint32_t)(vp - al));
                if (is_merge_key) {
                    yaml_merge_into_table(doc, tbl_node, ref);
                } else {
                    uint32_t cl = yaml_clone_node(doc, ref, 0);
                    if (anch) yaml_reg_anchor(&ctx, anch, anch_len, cl);
                    cfg_node_set_key(doc, cl, k_off, k_len, k_arena);
                    cfg_container_append(doc, tbl_node, cl);
                }
                p = next_line;
                continue;
            }

            /* Inline scalar value */
            uint64_t sv = 0;
            if (*vp == '"') {
                if (!yaml_parse_dq_str(doc, vp, le, &sv)) goto fail;
            } else if (*vp == '\'') {
                if (!yaml_parse_sq_str(doc, vp, le, &sv)) goto fail;
            } else {
                const char *ve = yaml_strip_inline_comment(vp, le);
                sv = yaml_type_plain_scalar(doc, vp, (size_t)(ve - vp));
            }
            uint32_t child = cfg_alloc_node(doc, sv);
            if (anch) yaml_reg_anchor(&ctx, anch, anch_len, child);
            cfg_node_set_key(doc, child, k_off, k_len, k_arena);
            cfg_container_append(doc, tbl_node, child);
            p = next_line;
            continue;
        }

        /* Bare root scalar document */
        if (!have_root) {
            uint64_t sv = 0;
            if (*p == '"') { if (!yaml_parse_dq_str(doc, p, le, &sv)) goto fail; }
            else if (*p == '\'') { if (!yaml_parse_sq_str(doc, p, le, &sv)) goto fail; }
            else if (*p == '|' || *p == '>') {
                p = yaml_parse_block_scalar(doc, p, end, -1, &sv);
                if (!p) goto fail;
                doc->nodes[root].val = sv;
                have_root = 1;
                continue;
            } else {
                const char *ve = yaml_strip_inline_comment(p, le);
                sv = yaml_type_plain_scalar(doc, p, (size_t)(ve - p));
            }
            doc->nodes[root].val = sv;
            have_root = 1;
            p = next_line;
            continue;
        }
        goto fail;
    }

    doc->valid = 1;
    free(ctx.anchors);
    return doc;

fail:
    free(ctx.anchors);
    doc->valid = 0;
    return doc;
}

/* ============================================================================
 * PART 3: PUBLIC RUNTIME API FOR `TomlDoc` & `YamlDoc` (Shared Zero-Copy Core)
 * ============================================================================ */

static int64_t cfg_is_valid(GraceCfgDoc *doc) { return (doc && doc->valid) ? 1 : 0; }
static int64_t cfg_root_kind(GraceCfgDoc *doc) { return (doc && doc->valid && doc->count > 1) ? (int64_t)cfg_kind(&doc->nodes[1]) : -1; }
static int64_t cfg_len(GraceCfgDoc *doc) { return (doc && doc->valid && doc->count > 1) ? (int64_t)cfg_container_len(doc, 1) : 0; }
static int64_t cfg_count_nodes(GraceCfgDoc *doc) { return (doc && doc->valid && doc->count > 1) ? (int64_t)(doc->count - 1) : 0; }

static int64_t cfg_has_key(GraceCfgDoc *doc, const char *key) {
    if (!doc || !doc->valid || doc->count <= 1 || !key || cfg_kind(&doc->nodes[1]) != CFG_TABLE) return 0;
    return cfg_table_lookup_lazy(doc, 1, key, (uint32_t)strlen(key)) != 0 ? 1 : 0;
}

static char *cfg_get_str(GraceCfgDoc *doc, const char *key) {
    if (!doc || !doc->valid || doc->count <= 1 || !key || cfg_kind(&doc->nodes[1]) != CFG_TABLE) {
        char *z = (char *)malloc(1); z[0] = '\0'; return z;
    }
    uint32_t nid = cfg_table_lookup_lazy(doc, 1, key, (uint32_t)strlen(key));
    if (nid == 0) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    return cfg_node_to_str(doc, &doc->nodes[nid]);
}

static int64_t cfg_get_i64(GraceCfgDoc *doc, const char *key) {
    if (!doc || !doc->valid || doc->count <= 1 || !key || cfg_kind(&doc->nodes[1]) != CFG_TABLE) return 0;
    uint32_t nid = cfg_table_lookup_lazy(doc, 1, key, (uint32_t)strlen(key));
    if (nid == 0) return 0;
    uint32_t k = cfg_kind(&doc->nodes[nid]);
    if (k == CFG_INT) return cfg_int_val(doc, &doc->nodes[nid]);
    if (k == CFG_BOOL) return (int64_t)(doc->nodes[nid].val & 1ULL);
    if (k == CFG_FLOAT) return (int64_t)cfg_float_val(doc, &doc->nodes[nid]);
    return 0;
}

static int64_t cfg_get_f64_bits(GraceCfgDoc *doc, const char *key) {
    double d = 0.0;
    if (doc && doc->valid && doc->count > 1 && key && cfg_kind(&doc->nodes[1]) == CFG_TABLE) {
        uint32_t nid = cfg_table_lookup_lazy(doc, 1, key, (uint32_t)strlen(key));
        if (nid != 0) {
            uint32_t k = cfg_kind(&doc->nodes[nid]);
            if (k == CFG_FLOAT) return doc->num_pool[(uint32_t)(doc->nodes[nid].val & 0x0FFFFFFFULL)];
            if (k == CFG_INT) d = (double)cfg_int_val(doc, &doc->nodes[nid]);
        }
    }
    int64_t bits = 0;
    memcpy(&bits, &d, sizeof(double));
    return bits;
}

static int64_t cfg_get_bool(GraceCfgDoc *doc, const char *key) {
    if (!doc || !doc->valid || doc->count <= 1 || !key || cfg_kind(&doc->nodes[1]) != CFG_TABLE) return 0;
    uint32_t nid = cfg_table_lookup_lazy(doc, 1, key, (uint32_t)strlen(key));
    if (nid == 0 || cfg_kind(&doc->nodes[nid]) != CFG_BOOL) return 0;
    return (int64_t)(doc->nodes[nid].val & 1ULL);
}

static int64_t cfg_has_path(GraceCfgDoc *doc, const char *path) {
    return cfg_resolve_path(doc, path) != 0 ? 1 : 0;
}

static char *cfg_get_path(GraceCfgDoc *doc, const char *path) {
    uint32_t nid = cfg_resolve_path(doc, path);
    if (nid == 0) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    return cfg_node_to_str(doc, &doc->nodes[nid]);
}

static int64_t cfg_get_path_i64(GraceCfgDoc *doc, const char *path) {
    uint32_t nid = cfg_resolve_path(doc, path);
    if (nid == 0) return 0;
    uint32_t k = cfg_kind(&doc->nodes[nid]);
    if (k == CFG_INT) return cfg_int_val(doc, &doc->nodes[nid]);
    if (k == CFG_BOOL) return (int64_t)(doc->nodes[nid].val & 1ULL);
    if (k == CFG_FLOAT) return (int64_t)cfg_float_val(doc, &doc->nodes[nid]);
    return 0;
}

static int64_t cfg_get_path_f64_bits(GraceCfgDoc *doc, const char *path) {
    double d = 0.0;
    uint32_t nid = cfg_resolve_path(doc, path);
    if (nid != 0) {
        uint32_t k = cfg_kind(&doc->nodes[nid]);
        if (k == CFG_FLOAT) return doc->num_pool[(uint32_t)(doc->nodes[nid].val & 0x0FFFFFFFULL)];
        if (k == CFG_INT) d = (double)cfg_int_val(doc, &doc->nodes[nid]);
    }
    int64_t bits = 0;
    memcpy(&bits, &d, sizeof(double));
    return bits;
}

static int64_t cfg_get_path_bool(GraceCfgDoc *doc, const char *path) {
    uint32_t nid = cfg_resolve_path(doc, path);
    if (nid == 0 || cfg_kind(&doc->nodes[nid]) != CFG_BOOL) return 0;
    return (int64_t)(doc->nodes[nid].val & 1ULL);
}

static int64_t cfg_path_len(GraceCfgDoc *doc, const char *path) {
    uint32_t nid = cfg_resolve_path(doc, path);
    return nid != 0 ? (int64_t)cfg_container_len(doc, nid) : 0;
}

static int64_t cfg_path_kind(GraceCfgDoc *doc, const char *path) {
    uint32_t nid = cfg_resolve_path(doc, path);
    return nid != 0 ? (int64_t)cfg_kind(&doc->nodes[nid]) : -1;
}

static int64_t cfg_at_i64(GraceCfgDoc *doc, int64_t idx) {
    if (!doc || !doc->valid || doc->count <= 1) return 0;
    uint32_t nid = cfg_array_at(doc, 1, idx);
    if (nid == 0) return 0;
    uint32_t k = cfg_kind(&doc->nodes[nid]);
    if (k == CFG_INT) return cfg_int_val(doc, &doc->nodes[nid]);
    if (k == CFG_BOOL) return (int64_t)(doc->nodes[nid].val & 1ULL);
    return 0;
}

static char *cfg_at_str(GraceCfgDoc *doc, int64_t idx) {
    if (!doc || !doc->valid || doc->count <= 1) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    uint32_t nid = cfg_array_at(doc, 1, idx);
    if (nid == 0) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    return cfg_node_to_str(doc, &doc->nodes[nid]);
}

/* Exported TOML symbols */
int64_t grace_toml_is_valid(GraceCfgDoc *d) { return cfg_is_valid(d); }
int64_t grace_toml_len(GraceCfgDoc *d) { return cfg_len(d); }
int64_t grace_toml_count_nodes(GraceCfgDoc *d) { return cfg_count_nodes(d); }
int64_t grace_toml_has_key(GraceCfgDoc *d, const char *k) { return cfg_has_key(d, k); }
char *grace_toml_get_str(GraceCfgDoc *d, const char *k) { return cfg_get_str(d, k); }
int64_t grace_toml_get_i64(GraceCfgDoc *d, const char *k) { return cfg_get_i64(d, k); }
int64_t grace_toml_get_f64(GraceCfgDoc *d, const char *k) { return cfg_get_f64_bits(d, k); }
int64_t grace_toml_get_bool(GraceCfgDoc *d, const char *k) { return cfg_get_bool(d, k); }
int64_t grace_toml_has_path(GraceCfgDoc *d, const char *p) { return cfg_has_path(d, p); }
char *grace_toml_get_path(GraceCfgDoc *d, const char *p) { return cfg_get_path(d, p); }
int64_t grace_toml_get_path_i64(GraceCfgDoc *d, const char *p) { return cfg_get_path_i64(d, p); }
int64_t grace_toml_get_path_f64(GraceCfgDoc *d, const char *p) { return cfg_get_path_f64_bits(d, p); }
int64_t grace_toml_get_path_bool(GraceCfgDoc *d, const char *p) { return cfg_get_path_bool(d, p); }
int64_t grace_toml_path_len(GraceCfgDoc *d, const char *p) { return cfg_path_len(d, p); }
int64_t grace_toml_path_kind(GraceCfgDoc *d, const char *p) { return cfg_path_kind(d, p); }
GraceStrVec *grace_toml_keys(GraceCfgDoc *d) { return cfg_doc_keys(d); }
char *grace_toml_to_json(GraceCfgDoc *d) { return cfg_doc_to_json(d); }
void grace_toml_free(GraceCfgDoc *d) { cfg_doc_free(d); }

int64_t grace_toml_validate(const char *s) {
    GraceCfgDoc *d = grace_toml_parse(s);
    int64_t ok = cfg_is_valid(d);
    cfg_doc_free(d);
    return ok;
}

char *grace_toml_str_to_json(const char *s) {
    GraceCfgDoc *d = grace_toml_parse(s);
    char *j = cfg_doc_to_json(d);
    cfg_doc_free(d);
    return j;
}

/* Exported YAML symbols */
int64_t grace_yaml_is_valid(GraceCfgDoc *d) { return cfg_is_valid(d); }
int64_t grace_yaml_root_kind(GraceCfgDoc *d) { return cfg_root_kind(d); }
int64_t grace_yaml_len(GraceCfgDoc *d) { return cfg_len(d); }
int64_t grace_yaml_count_nodes(GraceCfgDoc *d) { return cfg_count_nodes(d); }
int64_t grace_yaml_has_key(GraceCfgDoc *d, const char *k) { return cfg_has_key(d, k); }
char *grace_yaml_get_str(GraceCfgDoc *d, const char *k) { return cfg_get_str(d, k); }
int64_t grace_yaml_get_i64(GraceCfgDoc *d, const char *k) { return cfg_get_i64(d, k); }
int64_t grace_yaml_get_f64(GraceCfgDoc *d, const char *k) { return cfg_get_f64_bits(d, k); }
int64_t grace_yaml_get_bool(GraceCfgDoc *d, const char *k) { return cfg_get_bool(d, k); }
int64_t grace_yaml_has_path(GraceCfgDoc *d, const char *p) { return cfg_has_path(d, p); }
char *grace_yaml_get_path(GraceCfgDoc *d, const char *p) { return cfg_get_path(d, p); }
int64_t grace_yaml_get_path_i64(GraceCfgDoc *d, const char *p) { return cfg_get_path_i64(d, p); }
int64_t grace_yaml_get_path_f64(GraceCfgDoc *d, const char *p) { return cfg_get_path_f64_bits(d, p); }
int64_t grace_yaml_get_path_bool(GraceCfgDoc *d, const char *p) { return cfg_get_path_bool(d, p); }
int64_t grace_yaml_path_len(GraceCfgDoc *d, const char *p) { return cfg_path_len(d, p); }
int64_t grace_yaml_path_kind(GraceCfgDoc *d, const char *p) { return cfg_path_kind(d, p); }
int64_t grace_yaml_at_i64(GraceCfgDoc *d, int64_t idx) { return cfg_at_i64(d, idx); }
char *grace_yaml_at_str(GraceCfgDoc *d, int64_t idx) { return cfg_at_str(d, idx); }
GraceStrVec *grace_yaml_keys(GraceCfgDoc *d) { return cfg_doc_keys(d); }
char *grace_yaml_to_json(GraceCfgDoc *d) { return cfg_doc_to_json(d); }
void grace_yaml_free(GraceCfgDoc *d) { cfg_doc_free(d); }

int64_t grace_yaml_validate(const char *s) {
    GraceCfgDoc *d = grace_yaml_parse(s);
    int64_t ok = cfg_is_valid(d);
    cfg_doc_free(d);
    return ok;
}

char *grace_yaml_str_to_json(const char *s) {
    GraceCfgDoc *d = grace_yaml_parse(s);
    char *j = cfg_doc_to_json(d);
    cfg_doc_free(d);
    return j;
}

/* ============================================================================
 * PART 4: STREAMING `TomlBuilder` & `YamlBuilder`
 * ============================================================================ */

typedef struct {
    GraceStrBuilder *sb;
} GraceTomlBuilder;

static void grace_tb_write_key(GraceStrBuilder *sb, const char *k) {
    if (!k || !k[0]) { grace_sb_push_mem(sb, "\"\"", 2); return; }
    int bare = 1;
    for (const unsigned char *p = (const unsigned char *)k; *p; p++) {
        if (!TOML_BARE[*p]) { bare = 0; break; }
    }
    if (bare) grace_sb_push_str(sb, k);
    else grace_jb_write_str_escaped(sb, k);
}

GraceTomlBuilder *grace_tb_with_capacity(int64_t cap) {
    GraceTomlBuilder *tb = (GraceTomlBuilder *)calloc(1, sizeof(GraceTomlBuilder));
    if (!tb) grace_trap("oom", "failed to allocate TomlBuilder");
    tb->sb = grace_sb_with_capacity(cap > 16 ? cap : 128);
    return tb;
}
GraceTomlBuilder *grace_tb_new(void) { return grace_tb_with_capacity(128); }

void grace_tb_table(GraceTomlBuilder *tb, const char *name) {
    if (!tb || !name) return;
    if (tb->sb->len > 0) grace_sb_push_byte(tb->sb, '\n');
    grace_sb_push_byte(tb->sb, '[');
    grace_sb_push_str(tb->sb, name);
    grace_sb_push_mem(tb->sb, "]\n", 2);
}

void grace_tb_array_table(GraceTomlBuilder *tb, const char *name) {
    if (!tb || !name) return;
    if (tb->sb->len > 0) grace_sb_push_byte(tb->sb, '\n');
    grace_sb_push_mem(tb->sb, "[[", 2);
    grace_sb_push_str(tb->sb, name);
    grace_sb_push_mem(tb->sb, "]]\n", 3);
}

void grace_tb_kv_str(GraceTomlBuilder *tb, const char *k, const char *v) {
    if (!tb) return;
    grace_tb_write_key(tb->sb, k);
    grace_sb_push_mem(tb->sb, " = ", 3);
    grace_jb_write_str_escaped(tb->sb, v);
    grace_sb_push_byte(tb->sb, '\n');
}

void grace_tb_kv_i64(GraceTomlBuilder *tb, const char *k, int64_t v) {
    if (!tb) return;
    grace_tb_write_key(tb->sb, k);
    grace_sb_push_mem(tb->sb, " = ", 3);
    grace_sb_push_i64(tb->sb, v);
    grace_sb_push_byte(tb->sb, '\n');
}

void grace_tb_kv_f64(GraceTomlBuilder *tb, const char *k, int64_t bits) {
    if (!tb) return;
    grace_tb_write_key(tb->sb, k);
    grace_sb_push_mem(tb->sb, " = ", 3);
    grace_sb_push_f64(tb->sb, bits);
    grace_sb_push_byte(tb->sb, '\n');
}

void grace_tb_kv_bool(GraceTomlBuilder *tb, const char *k, int64_t v) {
    if (!tb) return;
    grace_tb_write_key(tb->sb, k);
    grace_sb_push_mem(tb->sb, v ? " = true\n" : " = false\n", v ? 8 : 9);
}

void grace_tb_kv_i64_array(GraceTomlBuilder *tb, const char *k, GraceVec *arr) {
    if (!tb) return;
    grace_tb_write_key(tb->sb, k);
    grace_sb_push_mem(tb->sb, " = [", 4);
    if (arr) {
        for (int64_t i = 0; i < arr->len; i++) {
            if (i > 0) grace_sb_push_mem(tb->sb, ", ", 2);
            grace_sb_push_i64(tb->sb, arr->data[i]);
        }
    }
    grace_sb_push_mem(tb->sb, "]\n", 2);
}

void grace_tb_kv_str_array(GraceTomlBuilder *tb, const char *k, GraceStrVec *arr) {
    if (!tb) return;
    grace_tb_write_key(tb->sb, k);
    grace_sb_push_mem(tb->sb, " = [", 4);
    if (arr) {
        for (int64_t i = 0; i < arr->len; i++) {
            if (i > 0) grace_sb_push_mem(tb->sb, ", ", 2);
            grace_jb_write_str_escaped(tb->sb, arr->data[i]);
        }
    }
    grace_sb_push_mem(tb->sb, "]\n", 2);
}

void grace_tb_comment(GraceTomlBuilder *tb, const char *text) {
    if (!tb) return;
    grace_sb_push_mem(tb->sb, "# ", 2);
    if (text) grace_sb_push_str(tb->sb, text);
    grace_sb_push_byte(tb->sb, '\n');
}

void grace_tb_blank(GraceTomlBuilder *tb) {
    if (tb) grace_sb_push_byte(tb->sb, '\n');
}

char *grace_tb_finish(GraceTomlBuilder *tb) {
    if (!tb || !tb->sb) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    return grace_sb_finish(tb->sb);
}

void grace_tb_free(GraceTomlBuilder *tb) {
    if (!tb) return;
    grace_sb_free(tb->sb);
    free(tb);
}

/* ---------- Streaming YamlBuilder ---------- */

typedef struct {
    GraceStrBuilder *sb;
    int indent;
} GraceYamlBuilder;

static void grace_yb_indent(GraceStrBuilder *sb, int n) {
    for (int i = 0; i < n; i++) grace_sb_push_byte(sb, ' ');
}

static int grace_yb_needs_quote(const char *s) {
    if (!s || !s[0]) return 1;
    if (strcmp(s, "true") == 0 || strcmp(s, "false") == 0 || strcmp(s, "null") == 0 ||
        strcmp(s, "True") == 0 || strcmp(s, "False") == 0 || strcmp(s, "Null") == 0 ||
        strcmp(s, "~") == 0) return 1;
    unsigned char c0 = (unsigned char)s[0];
    if (c0 == ' ' || c0 == '\t' || c0 == '-' || c0 == '?' || c0 == ':' || c0 == ',' ||
        c0 == '[' || c0 == ']' || c0 == '{' || c0 == '}' || c0 == '#' || c0 == '&' ||
        c0 == '*' || c0 == '!' || c0 == '|' || c0 == '>' || c0 == '\'' || c0 == '"' ||
        c0 == '%' || c0 == '@' || c0 == '`' || (c0 >= '0' && c0 <= '9')) return 1;
    size_t len = strlen(s);
    if (s[len - 1] == ' ' || s[len - 1] == '\t' || s[len - 1] == ':') return 1;
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if (c < 0x20u || c == '\n' || c == '\r' || c == '#') return 1;
        if (c == ':' && i + 1 < len && (s[i + 1] == ' ' || s[i + 1] == '\t')) return 1;
    }
    return 0;
}

static void grace_yb_write_scalar(GraceStrBuilder *sb, const char *v) {
    if (!v) { grace_sb_push_mem(sb, "\"\"", 2); return; }
    if (grace_yb_needs_quote(v)) grace_jb_write_str_escaped(sb, v);
    else grace_sb_push_str(sb, v);
}

GraceYamlBuilder *grace_yb_with_capacity(int64_t cap) {
    GraceYamlBuilder *yb = (GraceYamlBuilder *)calloc(1, sizeof(GraceYamlBuilder));
    if (!yb) grace_trap("oom", "failed to allocate YamlBuilder");
    yb->sb = grace_sb_with_capacity(cap > 16 ? cap : 128);
    return yb;
}
GraceYamlBuilder *grace_yb_new(void) { return grace_yb_with_capacity(128); }

void grace_yb_begin_map(GraceYamlBuilder *yb, const char *k) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_yb_write_scalar(yb->sb, k);
    grace_sb_push_mem(yb->sb, ":\n", 2);
    yb->indent += 2;
}

void grace_yb_end_map(GraceYamlBuilder *yb) {
    if (yb && yb->indent >= 2) yb->indent -= 2;
}

void grace_yb_begin_seq(GraceYamlBuilder *yb, const char *k) {
    grace_yb_begin_map(yb, k);
}

void grace_yb_end_seq(GraceYamlBuilder *yb) {
    grace_yb_end_map(yb);
}

void grace_yb_kv_str(GraceYamlBuilder *yb, const char *k, const char *v) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_yb_write_scalar(yb->sb, k);
    grace_sb_push_mem(yb->sb, ": ", 2);
    grace_yb_write_scalar(yb->sb, v);
    grace_sb_push_byte(yb->sb, '\n');
}

void grace_yb_kv_i64(GraceYamlBuilder *yb, const char *k, int64_t v) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_yb_write_scalar(yb->sb, k);
    grace_sb_push_mem(yb->sb, ": ", 2);
    grace_sb_push_i64(yb->sb, v);
    grace_sb_push_byte(yb->sb, '\n');
}

void grace_yb_kv_f64(GraceYamlBuilder *yb, const char *k, int64_t bits) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_yb_write_scalar(yb->sb, k);
    grace_sb_push_mem(yb->sb, ": ", 2);
    grace_sb_push_f64(yb->sb, bits);
    grace_sb_push_byte(yb->sb, '\n');
}

void grace_yb_kv_bool(GraceYamlBuilder *yb, const char *k, int64_t v) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_yb_write_scalar(yb->sb, k);
    grace_sb_push_mem(yb->sb, v ? ": true\n" : ": false\n", v ? 7 : 8);
}

void grace_yb_kv_null(GraceYamlBuilder *yb, const char *k) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_yb_write_scalar(yb->sb, k);
    grace_sb_push_mem(yb->sb, ": null\n", 7);
}

void grace_yb_item_str(GraceYamlBuilder *yb, const char *v) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_sb_push_mem(yb->sb, "- ", 2);
    grace_yb_write_scalar(yb->sb, v);
    grace_sb_push_byte(yb->sb, '\n');
}

void grace_yb_item_i64(GraceYamlBuilder *yb, int64_t v) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_sb_push_mem(yb->sb, "- ", 2);
    grace_sb_push_i64(yb->sb, v);
    grace_sb_push_byte(yb->sb, '\n');
}

void grace_yb_item_bool(GraceYamlBuilder *yb, int64_t v) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_sb_push_mem(yb->sb, v ? "- true\n" : "- false\n", v ? 7 : 8);
}

void grace_yb_comment(GraceYamlBuilder *yb, const char *text) {
    if (!yb) return;
    grace_yb_indent(yb->sb, yb->indent);
    grace_sb_push_mem(yb->sb, "# ", 2);
    if (text) grace_sb_push_str(yb->sb, text);
    grace_sb_push_byte(yb->sb, '\n');
}

char *grace_yb_finish(GraceYamlBuilder *yb) {
    if (!yb || !yb->sb) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    return grace_sb_finish(yb->sb);
}

void grace_yb_free(GraceYamlBuilder *yb) {
    if (!yb) return;
    grace_sb_free(yb->sb);
    free(yb);
}
