/* ---------- Fast UTF-8 Strings & StringBuilder ---------- */

static const char DIGITS2[201] =
    "0001020304050607080910111213141516171819"
    "2021222324252627282930313233343536373839"
    "4041424344454647484950515253545556575859"
    "6061626364656667686970717273747576777879"
    "8081828384858687888990919293949596979899";

static size_t grace_fmt_i64_buf(int64_t v, char buf[24]) {
    char tmp[24];
    char *p = tmp + 24;
    uint64_t u;
    int neg = 0;
    if (v < 0) { neg = 1; u = (uint64_t)(-(v + 1)) + 1ULL; }
    else u = (uint64_t)v;
    while (u >= 100) {
        uint64_t q = u / 100;
        size_t r = (size_t)(u - q * 100) * 2;
        u = q;
        p -= 2;
        p[0] = DIGITS2[r];
        p[1] = DIGITS2[r + 1];
    }
    if (u >= 10) {
        size_t r = (size_t)u * 2;
        p -= 2;
        p[0] = DIGITS2[r];
        p[1] = DIGITS2[r + 1];
    } else {
        *--p = (char)('0' + u);
    }
    if (neg) *--p = '-';
    size_t len = (size_t)(tmp + 24 - p);
    memcpy(buf, p, len);
    return len;
}

int64_t grace_str_len(const char *s) { return s ? (int64_t)strlen(s) : 0; }
int64_t grace_str_eq(const char *a, const char *b) {
    if (a == b) return 1;
    if (!a) a = "";
    if (!b) b = "";
    return strcmp(a, b) == 0 ? 1 : 0;
}
int64_t grace_str_cmp(const char *a, const char *b) {
    if (!a) a = "";
    if (!b) b = "";
    int c = strcmp(a, b);
    return c < 0 ? -1 : (c > 0 ? 1 : 0);
}
int64_t grace_str_find(const char *hay, const char *needle) {
    if (!hay || !needle) return -1;
    if (needle[0] == '\0') return 0;
    const char *p = strstr(hay, needle);
    return p ? (int64_t)(p - hay) : -1;
}
int64_t grace_str_starts_with(const char *s, const char *pref) {
    if (!s || !pref) return 0;
    size_t pl = strlen(pref);
    return strncmp(s, pref, pl) == 0 ? 1 : 0;
}
int64_t grace_str_ends_with(const char *s, const char *suf) {
    if (!s || !suf) return 0;
    size_t sl = strlen(s), fl = strlen(suf);
    if (fl > sl) return 0;
    return memcmp(s + sl - fl, suf, fl) == 0 ? 1 : 0;
}
int64_t grace_str_count_byte(const char *s, int64_t ch) {
    if (!s) return 0;
    return grace_count_byte_raw((const uint8_t *)s, (int64_t)strlen(s), (uint8_t)(ch & 0xFF));
}

int64_t grace_str_is_valid_utf8(const char *s) {
    if (!s) return 1;
    const uint8_t *p = (const uint8_t *)s;
    size_t len = strlen(s), i = 0;
    while (i < len) {
        /* 8-byte SWAR ASCII fast path */
        while (i + 8 <= len) {
            uint64_t w; memcpy(&w, p + i, 8);
            if (w & 0x8080808080808080ULL) break;
            i += 8;
        }
        if (i >= len) break;
        uint8_t c = p[i];
        if (c < 0x80u) { i++; continue; }
        if ((c & 0xE0u) == 0xC0u) {
            if (i + 1 >= len || c < 0xC2u || (p[i+1] & 0xC0u) != 0x80u) return 0;
            i += 2;
        } else if ((c & 0xF0u) == 0xE0u) {
            if (i + 2 >= len || (p[i+1] & 0xC0u) != 0x80u || (p[i+2] & 0xC0u) != 0x80u) return 0;
            if (c == 0xE0u && p[i+1] < 0xA0u) return 0;
            if (c == 0xEDu && p[i+1] >= 0xA0u) return 0; /* UTF-16 surrogates */
            i += 3;
        } else if ((c & 0xF8u) == 0xF0u) {
            if (i + 3 >= len || (p[i+1] & 0xC0u) != 0x80u || (p[i+2] & 0xC0u) != 0x80u || (p[i+3] & 0xC0u) != 0x80u) return 0;
            if (c == 0xF0u && p[i+1] < 0x90u) return 0;
            if (c > 0xF4u || (c == 0xF4u && p[i+1] > 0x8Fu)) return 0;
            i += 4;
        } else {
            return 0;
        }
    }
    return 1;
}

int64_t grace_str_parse_i64_or(const char *s, int64_t def) {
    if (!s) return def;
    while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') s++;
    int neg = 0;
    if (*s == '-') { neg = 1; s++; }
    else if (*s == '+') { s++; }
    if (*s < '0' || *s > '9') return def;
    uint64_t v = 0;
    while (*s >= '0' && *s <= '9') {
        v = v * 10 + (uint64_t)(*s - '0');
        s++;
    }
    while (*s == ' ' || *s == '\t' || *s == '\n' || *s == '\r') s++;
    if (*s != '\0') return def;
    return neg ? -(int64_t)v : (int64_t)v;
}

char *grace_str_trim(const char *s) {
    if (!s) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    while (*s == ' ' || *s == '\t' || *s == '\r' || *s == '\n') s++;
    size_t len = strlen(s);
    while (len > 0 && (s[len-1] == ' ' || s[len-1] == '\t' || s[len-1] == '\r' || s[len-1] == '\n')) len--;
    char *out = (char *)malloc(len + 1);
    memcpy(out, s, len);
    out[len] = '\0';
    return out;
}

char *grace_str_to_ascii_lower(const char *s) {
    if (!s) s = "";
    size_t len = strlen(s);
    char *out = (char *)malloc(len + 1);
    for (size_t i = 0; i < len; i++) {
        char c = s[i];
        out[i] = (c >= 'A' && c <= 'Z') ? (char)(c + 32) : c;
    }
    out[len] = '\0';
    return out;
}

char *grace_str_to_ascii_upper(const char *s) {
    if (!s) s = "";
    size_t len = strlen(s);
    char *out = (char *)malloc(len + 1);
    for (size_t i = 0; i < len; i++) {
        char c = s[i];
        out[i] = (c >= 'a' && c <= 'z') ? (char)(c - 32) : c;
    }
    out[len] = '\0';
    return out;
}

char *grace_str_from_i64(int64_t v) {
    char buf[24];
    size_t n = grace_fmt_i64_buf(v, buf);
    char *out = (char *)malloc(n + 1);
    memcpy(out, buf, n);
    out[n] = '\0';
    return out;
}

/* ---------- StringBuilder (Zero-Churn Contiguous UTF-8 Builder) ---------- */

typedef struct {
    char *data;
    int64_t len;
    int64_t cap;
} GraceStrBuilder;

GraceStrBuilder *grace_sb_with_capacity(int64_t cap) {
    GraceStrBuilder *sb = (GraceStrBuilder *)calloc(1, sizeof(GraceStrBuilder));
    if (!sb) grace_trap("oom", "failed to allocate StringBuilder");
    if (cap > 0) {
        sb->data = (char *)malloc((size_t)cap + 1);
        if (!sb->data) grace_trap("oom", "failed to allocate StringBuilder buffer");
        sb->cap = cap;
    }
    return sb;
}

GraceStrBuilder *grace_sb_new(void) { return grace_sb_with_capacity(32); }

static void grace_sb_reserve(GraceStrBuilder *sb, int64_t extra) {
    int64_t need = sb->len + extra;
    if (__builtin_expect(need <= sb->cap, 1)) return;
    int64_t ncap = sb->cap == 0 ? 64 : sb->cap;
    while (ncap < need) ncap *= 2;
    char *nd = (char *)realloc(sb->data, (size_t)ncap + 1);
    if (!nd) grace_trap("oom", "failed to grow StringBuilder");
    sb->data = nd;
    sb->cap = ncap;
}

static void grace_sb_push_mem(GraceStrBuilder *sb, const char *p, size_t n) {
    if (!sb || !p || n == 0) return;
    grace_sb_reserve(sb, (int64_t)n);
    memcpy(sb->data + sb->len, p, n);
    sb->len += (int64_t)n;
}

void grace_sb_push_str(GraceStrBuilder *sb, const char *s) {
    if (!sb || !s) return;
    int64_t n = (int64_t)strlen(s);
    if (n == 0) return;
    grace_sb_reserve(sb, n);
    memcpy(sb->data + sb->len, s, (size_t)n);
    sb->len += n;
}

void grace_sb_push_byte(GraceStrBuilder *sb, int64_t ch) {
    grace_sb_reserve(sb, 1);
    sb->data[sb->len++] = (char)(ch & 0xFF);
}

void grace_sb_push_i64(GraceStrBuilder *sb, int64_t v) {
    char buf[24];
    size_t n = grace_fmt_i64_buf(v, buf);
    grace_sb_reserve(sb, (int64_t)n);
    memcpy(sb->data + sb->len, buf, n);
    sb->len += (int64_t)n;
}

void grace_sb_push_f64(GraceStrBuilder *sb, int64_t f64_bits) {
    if (!sb) return;
    double d = 0.0;
    memcpy(&d, &f64_bits, sizeof(double));
    char buf[64];
    int n = snprintf(buf, sizeof(buf), "%.15g", d);
    if (n > 0) grace_sb_push_mem(sb, buf, (size_t)n);
}

int64_t grace_sb_len(GraceStrBuilder *sb) { return sb ? sb->len : 0; }
void grace_sb_clear(GraceStrBuilder *sb) { if (sb) sb->len = 0; }

char *grace_sb_finish(GraceStrBuilder *sb) {
    if (!sb || !sb->data) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    char *out = (char *)malloc((size_t)sb->len + 1);
    memcpy(out, sb->data, (size_t)sb->len);
    out[sb->len] = '\0';
    return out;
}

void grace_sb_free(GraceStrBuilder *sb) { if (!sb) return; free(sb->data); free(sb); }

/* ---------- High-Performance 8-Byte Compact Flat-Tape RFC 8259 JSON Parser ---------- */

enum {
    J_NULL = 0, J_BOOL = 1, J_INT = 2, J_FLOAT = 3, J_STR = 4, J_ARRAY = 5, J_OBJECT = 6
};

/* Every tape entry is a single 8-byte uint64_t (3x smaller than 24B DOM nodes!):
 *   bits 60..63 : kind (0..6)
 *   OBJECT/ARRAY: bits 30..59 = child count, bits 0..29 = next_idx (exclusive end of subtree)
 *   STR         : bits 24..59 = byte offset in src, bits 0..23 = byte len
 *   INT         : bits 0..59  = signed 60-bit integer (sign-extended on read)
 *   BOOL        : bit  0      = 0/1
 */
static inline uint64_t jt_pack_str(uint64_t off, uint64_t len) {
    return ((uint64_t)J_STR << 60) | ((off & 0xFFFFFFFFFULL) << 24) | (len & 0xFFFFFFULL);
}
static inline uint64_t jt_pack_cont(uint32_t kind, uint64_t count, uint64_t next_idx) {
    return ((uint64_t)kind << 60) | ((count & 0x3FFFFFFFULL) << 30) | (next_idx & 0x3FFFFFFFULL);
}
static inline uint64_t jt_pack_int(int64_t v) {
    return ((uint64_t)J_INT << 60) | ((uint64_t)v & 0x0FFFFFFFFFFFFFFFULL);
}
static inline uint32_t jt_kind(uint64_t t) { return (uint32_t)(t >> 60); }
static inline uint32_t jt_str_off(uint64_t t) { return (uint32_t)((t >> 24) & 0xFFFFFFFFFULL); }
static inline uint32_t jt_str_len(uint64_t t) { return (uint32_t)(t & 0xFFFFFFULL); }
static inline uint32_t jt_cont_len(uint64_t t) { return (uint32_t)((t >> 30) & 0x3FFFFFFFULL); }
static inline uint32_t jt_cont_next(uint64_t t) { return (uint32_t)(t & 0x3FFFFFFFULL); }
static inline int64_t jt_int_val(uint64_t t) {
    /* Sign-extend 60-bit signed integer */
    return ((int64_t)(t << 4)) >> 4;
}

typedef struct {
    const char *src; /* Non-owning view into caller str (LIFO RAII guarantees src outlives doc!) */
    size_t src_len;
    uint64_t *tape;
    uint32_t count;
    uint32_t cap;
    int valid;
} GraceJsonDoc;

static const uint8_t J_WS[256] = {
    [' '] = 1, ['\t'] = 1, ['\n'] = 1, ['\r'] = 1
};

static inline const char *j_skip_ws(const char *p) {
    while (__builtin_expect(J_WS[(uint8_t)*p], 0)) p++;
    return p;
}

__attribute__((noinline, cold))
static uint64_t *j_grow_tape(uint64_t *tape, uint32_t *cap_out) {
    uint32_t ncap = (*cap_out == 0) ? 64u : (*cap_out * 2u);
    uint64_t *nn = (uint64_t *)realloc(tape, (size_t)ncap * sizeof(uint64_t));
    if (!nn) grace_trap("oom", "failed to grow JsonDoc tape");
    *cap_out = ncap;
    return nn;
}

static inline const char *j_scan_str_chunk(const char *p, const char *end) {
#if defined(__SSE2__)
    const __m128i vquote = _mm_set1_epi8('"');
    const __m128i vslash = _mm_set1_epi8('\\');
    const __m128i vctrl  = _mm_set1_epi8(0x1f);
    while (p + 16 <= end) {
        __m128i ch = _mm_loadu_si128((const __m128i *)p);
        __m128i eq = _mm_cmpeq_epi8(ch, vquote);
        __m128i es = _mm_cmpeq_epi8(ch, vslash);
        __m128i ec = _mm_cmpeq_epi8(_mm_max_epu8(ch, vctrl), vctrl);
        int m = _mm_movemask_epi8(_mm_or_si128(_mm_or_si128(eq, es), ec));
        if (m != 0) return p + __builtin_ctz((unsigned int)m);
        p += 16;
    }
#elif defined(__aarch64__) || defined(__ARM_NEON)
    const uint8x16_t vquote = vdupq_n_u8('"');
    const uint8x16_t vslash = vdupq_n_u8('\\');
    const uint8x16_t vctrl  = vdupq_n_u8(0x20u);
    while (p + 16 <= end) {
        uint8x16_t ch = vld1q_u8((const uint8_t *)p);
        uint8x16_t hit = vorrq_u8(vorrq_u8(vceqq_u8(ch, vquote), vceqq_u8(ch, vslash)), vcltq_u8(ch, vctrl));
        uint64_t m = vget_lane_u64(vreinterpret_u64_u8(vshrn_n_u16(vreinterpretq_u16_u8(hit), 4)), 0);
        if (m != 0) return p + (__builtin_ctzll(m) >> 2);
        p += 16;
    }
#else
    while (p < end) {
        uint8_t c = (uint8_t)*p;
        if (c == '"' || c == '\\' || c < 0x20u) return p;
        p++;
    }
#endif
    return p;
}

/* Fully iterative, register-cached, SSE2-accelerated RFC 8259 flat-tape parser.
 * Zero recursion, zero aliased struct reloads, zero src copying. */
static const char *j_parse_iterative(GraceJsonDoc *doc, const char *p, const char *end) {
    struct { uint32_t id; uint32_t count; uint8_t is_obj; } stk[256];
    int sp = 0;
    const char *base = doc->src;
    uint64_t *tape = doc->tape;
    uint32_t count = doc->count;
    uint32_t cap = doc->cap;

#define J_PUSH(word) do { \
    if (__builtin_expect(count >= cap, 0)) tape = j_grow_tape(tape, &cap); \
    tape[count++] = (word); \
} while (0)

#define J_PARSE_STR(out_off, out_len) do { \
    if (__builtin_expect(*p != '"', 0)) goto fail; \
    p++; \
    const char *_st = p; \
    while (1) { \
        p = j_scan_str_chunk(p, end); \
        if (__builtin_expect(p >= end, 0)) goto fail; \
        uint8_t _c = (uint8_t)*p; \
        if (__builtin_expect(_c == '"', 1)) { \
            (out_off) = (uint32_t)(_st - base); \
            (out_len) = (uint32_t)(p - _st); \
            p++; \
            break; \
        } \
        if (__builtin_expect(_c == '\\', 0)) { \
            p++; \
            if (p >= end) goto fail; \
            char _e = *p++; \
            if (_e == '"' || _e == '\\' || _e == '/' || _e == 'b' || _e == 'f' || _e == 'n' || _e == 'r' || _e == 't') continue; \
            if (_e == 'u') { \
                if (p + 4 > end) goto fail; \
                for (int _k = 0; _k < 4; _k++) { if (hex_nibble((uint8_t)p[_k]) < 0) goto fail; } \
                p += 4; \
                continue; \
            } \
            goto fail; \
        } \
        if (__builtin_expect(_c < 0x20u, 0)) goto fail; \
        p++; \
    } \
} while (0)

    p = j_skip_ws(p);
    if (__builtin_expect(p >= end, 0)) goto fail;

    while (1) {
        char c = *p;
        if (c == '"') {
            uint32_t so = 0, sl = 0;
            J_PARSE_STR(so, sl);
            J_PUSH(jt_pack_str(so, sl));
        } else if ((uint8_t)(c - '0') <= 9u || c == '-') {
            const char *num_start = p;
            int neg = 0;
            if (c == '-') { neg = 1; p++; }
            uint64_t uv = 0;
            if (*p == '0') {
                p++;
                if (__builtin_expect((uint8_t)(*p - '0') <= 9u, 0)) goto fail;
            } else if (__builtin_expect((uint8_t)(*p - '1') <= 8u, 1)) {
                do {
                    uv = uv * 10 + (uint64_t)(*p - '0');
                    p++;
                } while ((uint8_t)(*p - '0') <= 9u);
            } else {
                goto fail;
            }
            int is_float = 0;
            if (__builtin_expect(*p == '.', 0)) {
                is_float = 1; p++;
                if ((uint8_t)(*p - '0') > 9u) goto fail;
                while ((uint8_t)(*p - '0') <= 9u) p++;
            }
            if (__builtin_expect(*p == 'e' || *p == 'E', 0)) {
                is_float = 1; p++;
                if (*p == '+' || *p == '-') p++;
                if ((uint8_t)(*p - '0') > 9u) goto fail;
                while ((uint8_t)(*p - '0') <= 9u) p++;
            }
            if (is_float) {
                uint64_t foff = (uint64_t)(num_start - base);
                uint64_t flen = (uint64_t)(p - num_start);
                J_PUSH(((uint64_t)J_FLOAT << 60) | ((foff & 0xFFFFFFFFFULL) << 24) | (flen & 0xFFFFFFULL));
            } else {
                int64_t ival = neg ? -(int64_t)uv : (int64_t)uv;
                J_PUSH(jt_pack_int(ival));
            }
        } else if (c == '{') {
            if (__builtin_expect(sp >= 256, 0)) goto fail;
            uint32_t id = count;
            J_PUSH(0);
            p++;
            if (__builtin_expect(J_WS[(uint8_t)*p], 0)) p = j_skip_ws(p);
            if (__builtin_expect(*p == '}', 0)) {
                tape[id] = jt_pack_cont(J_OBJECT, 0, count);
                p++;
            } else {
                stk[sp].id = id; stk[sp].count = 0; stk[sp].is_obj = 1; sp++;
                uint32_t ko = 0, kl = 0;
                J_PARSE_STR(ko, kl);
                J_PUSH(jt_pack_str(ko, kl));
                if (__builtin_expect(*p == ':', 1)) { p++; }
                else { p = j_skip_ws(p); if (*p != ':') goto fail; p++; }
                if (__builtin_expect(J_WS[(uint8_t)*p], 0)) p = j_skip_ws(p);
                continue;
            }
        } else if (c == '[') {
            if (__builtin_expect(sp >= 256, 0)) goto fail;
            uint32_t id = count;
            J_PUSH(0);
            p++;
            if (__builtin_expect(J_WS[(uint8_t)*p], 0)) p = j_skip_ws(p);
            if (__builtin_expect(*p == ']', 0)) {
                tape[id] = jt_pack_cont(J_ARRAY, 0, count);
                p++;
            } else {
                stk[sp].id = id; stk[sp].count = 0; stk[sp].is_obj = 0; sp++;
                continue;
            }
        } else if (c == 't' && p + 4 <= end && memcmp(p, "true", 4) == 0) {
            J_PUSH(((uint64_t)J_BOOL << 60) | 1ULL);
            p += 4;
        } else if (c == 'f' && p + 5 <= end && memcmp(p, "false", 5) == 0) {
            J_PUSH(((uint64_t)J_BOOL << 60));
            p += 5;
        } else if (c == 'n' && p + 4 <= end && memcmp(p, "null", 4) == 0) {
            J_PUSH(((uint64_t)J_NULL << 60));
            p += 4;
        } else {
            goto fail;
        }

        /* Value finished: unwind containers or advance to next sibling */
        while (sp > 0) {
            stk[sp - 1].count++;
            if (__builtin_expect(*p == ',', 1)) {
                p++;
                if (__builtin_expect(J_WS[(uint8_t)*p], 0)) p = j_skip_ws(p);
                if (stk[sp - 1].is_obj) {
                    uint32_t ko = 0, kl = 0;
                    J_PARSE_STR(ko, kl);
                    J_PUSH(jt_pack_str(ko, kl));
                    if (__builtin_expect(*p == ':', 1)) { p++; }
                    else { p = j_skip_ws(p); if (*p != ':') goto fail; p++; }
                    if (__builtin_expect(J_WS[(uint8_t)*p], 0)) p = j_skip_ws(p);
                }
                goto next_val;
            }
            if (__builtin_expect(J_WS[(uint8_t)*p], 0)) {
                p = j_skip_ws(p);
                if (*p == ',') {
                    p++;
                    if (__builtin_expect(J_WS[(uint8_t)*p], 0)) p = j_skip_ws(p);
                    if (stk[sp - 1].is_obj) {
                        uint32_t ko = 0, kl = 0;
                        J_PARSE_STR(ko, kl);
                        J_PUSH(jt_pack_str(ko, kl));
                        if (__builtin_expect(*p == ':', 1)) { p++; }
                        else { p = j_skip_ws(p); if (*p != ':') goto fail; p++; }
                        if (__builtin_expect(J_WS[(uint8_t)*p], 0)) p = j_skip_ws(p);
                    }
                    goto next_val;
                }
            }
            if (stk[sp - 1].is_obj && *p == '}') {
                sp--;
                tape[stk[sp].id] = jt_pack_cont(J_OBJECT, stk[sp].count, count);
                p++;
                continue;
            }
            if (!stk[sp - 1].is_obj && *p == ']') {
                sp--;
                tape[stk[sp].id] = jt_pack_cont(J_ARRAY, stk[sp].count, count);
                p++;
                continue;
            }
            goto fail;
        }
        doc->tape = tape;
        doc->count = count;
        doc->cap = cap;
        return p;
    next_val:;
    }

fail:
    doc->tape = tape;
    doc->count = count;
    doc->cap = cap;
    return NULL;
#undef J_PUSH
#undef J_PARSE_STR
}

GraceJsonDoc *grace_json_parse(const char *s) {
    GraceJsonDoc *doc = (GraceJsonDoc *)calloc(1, sizeof(GraceJsonDoc));
    if (!doc) grace_trap("oom", "failed to allocate JsonDoc");
    if (!s) return doc;
    size_t len = strlen(s);
    doc->src = s;
    doc->src_len = len;
    doc->cap = (uint32_t)(len / 5 + 32);
    size_t tape_bytes = (size_t)doc->cap * sizeof(uint64_t);
    doc->tape = (uint64_t *)malloc(tape_bytes);
    if (!doc->tape) grace_trap("oom", "failed to allocate JsonDoc tape");
    grace_hint_hugepage(doc->tape, tape_bytes);
    const char *end = s + len;
    const char *after = j_parse_iterative(doc, s, end);
    if (after) {
        after = j_skip_ws(after);
        if (after == end) doc->valid = 1;
    }
    return doc;
}

int64_t grace_json_is_valid(GraceJsonDoc *doc) { return (doc && doc->valid) ? 1 : 0; }
int64_t grace_json_root_kind(GraceJsonDoc *doc) { return (doc && doc->valid && doc->count > 0) ? (int64_t)jt_kind(doc->tape[0]) : -1; }
int64_t grace_json_len(GraceJsonDoc *doc) {
    if (!doc || !doc->valid || doc->count == 0) return 0;
    uint32_t k = jt_kind(doc->tape[0]);
    return (k == J_ARRAY || k == J_OBJECT) ? (int64_t)jt_cont_len(doc->tape[0]) : 0;
}
int64_t grace_json_count_nodes(GraceJsonDoc *doc) { return (doc && doc->valid) ? (int64_t)doc->count : 0; }

static inline uint32_t jt_next_of(const uint64_t *tape, uint32_t idx) {
    uint32_t k = jt_kind(tape[idx]);
    return (k == J_ARRAY || k == J_OBJECT) ? jt_cont_next(tape[idx]) : (idx + 1);
}

static int32_t grace_json_find_key_idx(GraceJsonDoc *doc, const char *key) {
    if (!doc || !doc->valid || doc->count == 0 || jt_kind(doc->tape[0]) != J_OBJECT || !key) return -1;
    size_t klen = strlen(key);
    uint32_t i = 1;
    uint32_t end = jt_cont_next(doc->tape[0]);
    while (i < end) {
        uint64_t kt = doc->tape[i];
        uint32_t val_idx = i + 1;
        if (jt_str_len(kt) == (uint32_t)klen && memcmp(doc->src + jt_str_off(kt), key, klen) == 0) {
            return (int32_t)val_idx;
        }
        i = jt_next_of(doc->tape, val_idx);
    }
    return -1;
}

int64_t grace_json_get_i64(GraceJsonDoc *doc, const char *key) {
    int32_t idx = grace_json_find_key_idx(doc, key);
    if (idx < 0) return 0;
    uint64_t t = doc->tape[idx];
    uint32_t k = jt_kind(t);
    if (k == J_INT) return jt_int_val(t);
    if (k == J_BOOL) return (int64_t)(t & 1ULL);
    return 0;
}

static int64_t grace_json_node_to_f64_bits(GraceJsonDoc *doc, int32_t idx) {
    double v = 0.0;
    if (doc && idx >= 0 && (uint32_t)idx < doc->count) {
        uint64_t t = doc->tape[idx];
        uint32_t k = jt_kind(t);
        if (k == J_INT) {
            v = (double)jt_int_val(t);
        } else if (k == J_FLOAT) {
            uint32_t off = jt_str_off(t);
            uint32_t len = jt_str_len(t);
            char tmp[128];
            size_t clen = len < sizeof(tmp) - 1 ? len : sizeof(tmp) - 1;
            if (doc->src && off + clen <= doc->src_len) {
                memcpy(tmp, doc->src + off, clen);
                tmp[clen] = '\0';
                v = strtod(tmp, NULL);
            }
        }
    }
    int64_t bits = 0;
    memcpy(&bits, &v, 8);
    return bits;
}

int64_t grace_json_get_f64(GraceJsonDoc *doc, const char *key) {
    int32_t idx = grace_json_find_key_idx(doc, key);
    return grace_json_node_to_f64_bits(doc, idx);
}

int64_t grace_json_get_bool(GraceJsonDoc *doc, const char *key) {
    int32_t idx = grace_json_find_key_idx(doc, key);
    if (idx < 0 || jt_kind(doc->tape[idx]) != J_BOOL) return 0;
    return (int64_t)(doc->tape[idx] & 1ULL);
}

static char *grace_json_unescape_slice(const char *src, uint32_t len) {
    if (!src || len == 0) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    if (!memchr(src, '\\', len)) {
        char *out = (char *)malloc((size_t)len + 1);
        memcpy(out, src, len);
        out[len] = '\0';
        return out;
    }
    char *out = (char *)malloc((size_t)len + 1);
    size_t o = 0;
    for (uint32_t i = 0; i < len; i++) {
        if (src[i] == '\\' && i + 1 < len) {
            char e = src[++i];
            switch (e) {
                case '"':  out[o++] = '"';  break;
                case '\\': out[o++] = '\\'; break;
                case '/':  out[o++] = '/';  break;
                case 'b':  out[o++] = '\b'; break;
                case 'f':  out[o++] = '\f'; break;
                case 'n':  out[o++] = '\n'; break;
                case 'r':  out[o++] = '\r'; break;
                case 't':  out[o++] = '\t'; break;
                case 'u':
                    if (i + 4 < len) {
                        int h0 = hex_nibble((uint8_t)src[i + 1]);
                        int h1 = hex_nibble((uint8_t)src[i + 2]);
                        int h2 = hex_nibble((uint8_t)src[i + 3]);
                        int h3 = hex_nibble((uint8_t)src[i + 4]);
                        if (h0 >= 0 && h1 >= 0 && h2 >= 0 && h3 >= 0) {
                            uint32_t cp = (uint32_t)((h0 << 12) | (h1 << 8) | (h2 << 4) | h3);
                            i += 4;
                            if (cp < 0x80) {
                                out[o++] = (char)cp;
                            } else if (cp < 0x800) {
                                out[o++] = (char)(0xC0 | (cp >> 6));
                                out[o++] = (char)(0x80 | (cp & 0x3F));
                            } else {
                                out[o++] = (char)(0xE0 | (cp >> 12));
                                out[o++] = (char)(0x80 | ((cp >> 6) & 0x3F));
                                out[o++] = (char)(0x80 | (cp & 0x3F));
                            }
                            break;
                        }
                    }
                    out[o++] = 'u';
                    break;
                default: out[o++] = e; break;
            }
        } else {
            out[o++] = src[i];
        }
    }
    out[o] = '\0';
    return out;
}

int64_t grace_json_has_key(GraceJsonDoc *doc, const char *key) {
    return grace_json_find_key_idx(doc, key) >= 0 ? 1 : 0;
}

char *grace_json_get_str(GraceJsonDoc *doc, const char *key) {
    int32_t idx = grace_json_find_key_idx(doc, key);
    if (idx < 0 || jt_kind(doc->tape[idx]) != J_STR) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    uint64_t t = doc->tape[idx];
    return grace_json_unescape_slice(doc->src + jt_str_off(t), jt_str_len(t));
}

static int32_t grace_json_path_idx(GraceJsonDoc *doc, const char *dot_path) {
    if (!doc || !doc->valid || doc->count == 0 || !dot_path || !dot_path[0]) return -1;
    uint32_t cur = 0;
    const char *p = dot_path;
    while (*p) {
        const char *dot = strchr(p, '.');
        size_t slen = dot ? (size_t)(dot - p) : strlen(p);
        uint32_t kind = jt_kind(doc->tape[cur]);
        if (kind == J_OBJECT) {
            uint32_t i = cur + 1;
            uint32_t end = jt_cont_next(doc->tape[cur]);
            int found = 0;
            while (i < end) {
                uint64_t kt = doc->tape[i];
                uint32_t val_idx = i + 1;
                if (jt_str_len(kt) == (uint32_t)slen && memcmp(doc->src + jt_str_off(kt), p, slen) == 0) {
                    cur = val_idx;
                    found = 1;
                    break;
                }
                i = jt_next_of(doc->tape, val_idx);
            }
            if (!found) return -1;
        } else if (kind == J_ARRAY) {
            int64_t target = 0;
            for (size_t k = 0; k < slen; k++) {
                if (p[k] < '0' || p[k] > '9') return -1;
                target = target * 10 + (p[k] - '0');
            }
            uint32_t i = cur + 1;
            uint32_t end = jt_cont_next(doc->tape[cur]);
            int64_t idx = 0;
            int found = 0;
            while (i < end) {
                if (idx == target) { cur = i; found = 1; break; }
                i = jt_next_of(doc->tape, i);
                idx++;
            }
            if (!found) return -1;
        } else {
            return -1;
        }
        if (!dot) break;
        p = dot + 1;
    }
    return (int32_t)cur;
}

char *grace_json_get_path(GraceJsonDoc *doc, const char *dot_path) {
    int32_t idx = grace_json_path_idx(doc, dot_path);
    if (idx < 0) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    uint64_t t = doc->tape[idx];
    uint32_t k = jt_kind(t);
    if (k == J_STR) return grace_json_unescape_slice(doc->src + jt_str_off(t), jt_str_len(t));
    if (k == J_INT) return grace_str_from_i64(jt_int_val(t));
    if (k == J_BOOL) {
        const char *b = (t & 1ULL) ? "true" : "false";
        size_t n = strlen(b);
        char *out = (char *)malloc(n + 1);
        memcpy(out, b, n + 1);
        return out;
    }
    if (k == J_NULL) {
        char *out = (char *)malloc(5);
        memcpy(out, "null", 5);
        return out;
    }
    char *z = (char *)malloc(1);
    z[0] = '\0';
    return z;
}

int64_t grace_json_get_path_i64(GraceJsonDoc *doc, const char *dot_path) {
    int32_t idx = grace_json_path_idx(doc, dot_path);
    if (idx < 0) return 0;
    uint64_t t = doc->tape[idx];
    uint32_t k = jt_kind(t);
    if (k == J_INT) return jt_int_val(t);
    if (k == J_BOOL) return (int64_t)(t & 1ULL);
    return 0;
}

static int32_t grace_json_arr_elem_idx(GraceJsonDoc *doc, int64_t target) {
    if (!doc || !doc->valid || doc->count == 0 || jt_kind(doc->tape[0]) != J_ARRAY || target < 0) return -1;
    uint32_t i = 1, end = jt_cont_next(doc->tape[0]);
    int64_t cur = 0;
    while (i < end) {
        if (cur == target) return (int32_t)i;
        i = jt_next_of(doc->tape, i);
        cur++;
    }
    return -1;
}

int64_t grace_json_at_i64(GraceJsonDoc *doc, int64_t idx) {
    int32_t n = grace_json_arr_elem_idx(doc, idx);
    if (n < 0) return 0;
    uint64_t t = doc->tape[n];
    return jt_kind(t) == J_INT ? jt_int_val(t) : (jt_kind(t) == J_BOOL ? (int64_t)(t & 1ULL) : 0);
}

int64_t grace_json_at_f64(GraceJsonDoc *doc, int64_t idx) {
    int32_t n = grace_json_arr_elem_idx(doc, idx);
    return grace_json_node_to_f64_bits(doc, n);
}

int64_t grace_json_at_bool(GraceJsonDoc *doc, int64_t idx) {
    int32_t n = grace_json_arr_elem_idx(doc, idx);
    if (n < 0 || jt_kind(doc->tape[n]) != J_BOOL) return 0;
    return (int64_t)(doc->tape[n] & 1ULL);
}

char *grace_json_at_str(GraceJsonDoc *doc, int64_t idx) {
    int32_t n = grace_json_arr_elem_idx(doc, idx);
    if (n < 0 || jt_kind(doc->tape[n]) != J_STR) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    uint64_t t = doc->tape[n];
    return grace_json_unescape_slice(doc->src + jt_str_off(t), jt_str_len(t));
}

void grace_json_free(GraceJsonDoc *doc) {
    if (!doc) return;
    free(doc->tape);
    free(doc);
}

int64_t grace_json_validate(const char *s) {
    GraceJsonDoc *d = grace_json_parse(s);
    int64_t ok = grace_json_is_valid(d);
    grace_json_free(d);
    return ok;
}

char *grace_json_minify(const char *s) {
    if (!s) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    size_t len = strlen(s);
    char *out = (char *)malloc(len + 1);
    size_t o = 0;
    int in_str = 0, esc = 0;
    for (size_t i = 0; i < len; i++) {
        char c = s[i];
        if (in_str) {
            out[o++] = c;
            if (esc) esc = 0;
            else if (c == '\\') esc = 1;
            else if (c == '"') in_str = 0;
        } else {
            if (c == ' ' || c == '\t' || c == '\n' || c == '\r') continue;
            if (c == '"') in_str = 1;
            out[o++] = c;
        }
    }
    out[o] = '\0';
    return out;
}

char *grace_json_stringify_i64_vec(GraceVec *v) {
    GraceStrBuilder *sb = grace_sb_with_capacity(v ? v->len * 8 + 4 : 4);
    grace_sb_push_byte(sb, '[');
    if (v) {
        for (int64_t i = 0; i < v->len; i++) {
            if (i > 0) grace_sb_push_byte(sb, ',');
            grace_sb_push_i64(sb, v->data[i]);
        }
    }
    grace_sb_push_byte(sb, ']');
    char *res = grace_sb_finish(sb);
    grace_sb_free(sb);
    return res;
}

/* ---------- Ergonomic RFC 8259 JsonBuilder (`std.json`) ---------- */

typedef struct {
    GraceStrBuilder *sb;
    uint8_t need_comma[64];
    int depth;
    int expect_val;
} GraceJsonBuilder;

static void grace_jb_write_str_escaped(GraceStrBuilder *sb, const char *s) {
    grace_sb_push_byte(sb, '"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            unsigned char c = *p;
            switch (c) {
                case '"':  grace_sb_push_mem(sb, "\\\"", 2); break;
                case '\\': grace_sb_push_mem(sb, "\\\\", 2); break;
                case '\b': grace_sb_push_mem(sb, "\\b", 2); break;
                case '\f': grace_sb_push_mem(sb, "\\f", 2); break;
                case '\n': grace_sb_push_mem(sb, "\\n", 2); break;
                case '\r': grace_sb_push_mem(sb, "\\r", 2); break;
                case '\t': grace_sb_push_mem(sb, "\\t", 2); break;
                default:
                    if (c < 0x20) {
                        char esc[7];
                        snprintf(esc, sizeof(esc), "\\u%04x", (unsigned)c);
                        grace_sb_push_mem(sb, esc, 6);
                    } else {
                        grace_sb_push_byte(sb, (int64_t)c);
                    }
                    break;
            }
        }
    }
    grace_sb_push_byte(sb, '"');
}

static void grace_jb_before_val(GraceJsonBuilder *jb) {
    if (jb->expect_val) {
        jb->expect_val = 0;
        return;
    }
    if (jb->depth > 0) {
        if (jb->need_comma[jb->depth - 1]) grace_sb_push_byte(jb->sb, ',');
        jb->need_comma[jb->depth - 1] = 1;
    }
}

GraceJsonBuilder *grace_jb_with_capacity(int64_t cap) {
    GraceJsonBuilder *jb = (GraceJsonBuilder *)calloc(1, sizeof(GraceJsonBuilder));
    if (!jb) grace_trap("oom", "failed to allocate JsonBuilder");
    jb->sb = grace_sb_with_capacity(cap > 16 ? cap : 64);
    return jb;
}

GraceJsonBuilder *grace_jb_new(void) { return grace_jb_with_capacity(128); }

void grace_jb_begin_obj(GraceJsonBuilder *jb) {
    if (!jb) return;
    grace_jb_before_val(jb);
    grace_sb_push_byte(jb->sb, '{');
    if (jb->depth < 64) { jb->need_comma[jb->depth++] = 0; }
}

void grace_jb_end_obj(GraceJsonBuilder *jb) {
    if (!jb) return;
    grace_sb_push_byte(jb->sb, '}');
    if (jb->depth > 0) jb->depth--;
    jb->expect_val = 0;
}

void grace_jb_begin_arr(GraceJsonBuilder *jb) {
    if (!jb) return;
    grace_jb_before_val(jb);
    grace_sb_push_byte(jb->sb, '[');
    if (jb->depth < 64) { jb->need_comma[jb->depth++] = 0; }
}

void grace_jb_end_arr(GraceJsonBuilder *jb) {
    if (!jb) return;
    grace_sb_push_byte(jb->sb, ']');
    if (jb->depth > 0) jb->depth--;
    jb->expect_val = 0;
}

void grace_jb_key(GraceJsonBuilder *jb, const char *k) {
    if (!jb) return;
    if (jb->depth > 0) {
        if (jb->need_comma[jb->depth - 1]) grace_sb_push_byte(jb->sb, ',');
        jb->need_comma[jb->depth - 1] = 1;
    }
    grace_jb_write_str_escaped(jb->sb, k ? k : "");
    grace_sb_push_byte(jb->sb, ':');
    jb->expect_val = 1;
}

void grace_jb_kv_str(GraceJsonBuilder *jb, const char *k, const char *v) {
    if (!jb) return;
    grace_jb_key(jb, k);
    jb->expect_val = 0;
    grace_jb_write_str_escaped(jb->sb, v ? v : "");
}

void grace_jb_kv_i64(GraceJsonBuilder *jb, const char *k, int64_t v) {
    if (!jb) return;
    grace_jb_key(jb, k);
    jb->expect_val = 0;
    grace_sb_push_i64(jb->sb, v);
}

void grace_jb_kv_f64(GraceJsonBuilder *jb, const char *k, int64_t f64_bits) {
    if (!jb) return;
    grace_jb_key(jb, k);
    jb->expect_val = 0;
    char *s = grace_str_from_f64(f64_bits, -1);
    grace_sb_push_str(jb->sb, s);
    free(s);
}

void grace_jb_kv_bool(GraceJsonBuilder *jb, const char *k, int64_t v) {
    if (!jb) return;
    grace_jb_key(jb, k);
    jb->expect_val = 0;
    if (v) grace_sb_push_mem(jb->sb, "true", 4);
    else grace_sb_push_mem(jb->sb, "false", 5);
}

void grace_jb_kv_null(GraceJsonBuilder *jb, const char *k) {
    if (!jb) return;
    grace_jb_key(jb, k);
    jb->expect_val = 0;
    grace_sb_push_mem(jb->sb, "null", 4);
}

void grace_jb_kv_raw(GraceJsonBuilder *jb, const char *k, const char *raw) {
    if (!jb) return;
    grace_jb_key(jb, k);
    jb->expect_val = 0;
    grace_sb_push_str(jb->sb, (raw && raw[0]) ? raw : "null");
}

void grace_jb_push_str(GraceJsonBuilder *jb, const char *v) {
    if (!jb) return;
    grace_jb_before_val(jb);
    grace_jb_write_str_escaped(jb->sb, v ? v : "");
}

void grace_jb_push_i64(GraceJsonBuilder *jb, int64_t v) {
    if (!jb) return;
    grace_jb_before_val(jb);
    grace_sb_push_i64(jb->sb, v);
}

void grace_jb_push_f64(GraceJsonBuilder *jb, int64_t f64_bits) {
    if (!jb) return;
    grace_jb_before_val(jb);
    char *s = grace_str_from_f64(f64_bits, -1);
    grace_sb_push_str(jb->sb, s);
    free(s);
}

void grace_jb_push_bool(GraceJsonBuilder *jb, int64_t v) {
    if (!jb) return;
    grace_jb_before_val(jb);
    if (v) grace_sb_push_mem(jb->sb, "true", 4);
    else grace_sb_push_mem(jb->sb, "false", 5);
}

void grace_jb_push_null(GraceJsonBuilder *jb) {
    if (!jb) return;
    grace_jb_before_val(jb);
    grace_sb_push_mem(jb->sb, "null", 4);
}

void grace_jb_push_raw(GraceJsonBuilder *jb, const char *raw) {
    if (!jb) return;
    grace_jb_before_val(jb);
    grace_sb_push_str(jb->sb, (raw && raw[0]) ? raw : "null");
}

char *grace_jb_finish(GraceJsonBuilder *jb) {
    if (!jb || !jb->sb) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    return grace_sb_finish(jb->sb);
}

void grace_jb_free(GraceJsonBuilder *jb) {
    if (!jb) return;
    grace_sb_free(jb->sb);
    free(jb);
}

/* ---------- OS I/O, Filesystem, Monotonic Time ---------- */

void grace_io_print(const char *s) { if (s) fputs(s, stdout); }
void grace_io_println(const char *s) { puts(s ? s : ""); }
void grace_io_eprintln(const char *s) { fprintf(stderr, "%s\n", s ? s : ""); }
void grace_io_flush(void) { fflush(stdout); }

char *grace_fs_read_text(const char *path) {
    if (!path) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
#ifdef _WIN32
    FILE *f = fopen(path, "rb");
    if (!f) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    struct _stat64 st;
    size_t sz = (_stat64(path, &st) == 0 && st.st_size > 0) ? (size_t)st.st_size : 0;
    char *buf = (char *)malloc(sz + 1);
    if (!buf) { fclose(f); grace_trap("oom", "failed to allocate file buffer"); }
    size_t got = sz > 0 ? fread(buf, 1, sz, f) : 0;
    buf[got] = '\0';
    fclose(f);
    return buf;
#else
    int fd = open(path, O_RDONLY);
    if (fd < 0) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    struct stat st;
    size_t sz = (fstat(fd, &st) == 0 && st.st_size > 0) ? (size_t)st.st_size : 0;
    char *buf = (char *)malloc(sz + 1);
    if (!buf) { close(fd); grace_trap("oom", "failed to allocate file buffer"); }
    grace_hint_hugepage(buf, sz + 1);
    size_t off = 0;
    while (off < sz) {
        ssize_t n = read(fd, buf + off, sz - off);
        if (n <= 0) break;
        off += (size_t)n;
    }
    buf[off] = '\0';
    close(fd);
    return buf;
#endif
}

GraceBytes *grace_fs_read_bytes(const char *path) {
    if (!path) return grace_bytes_new();
#ifdef _WIN32
    FILE *f = fopen(path, "rb");
    if (!f) return grace_bytes_new();
    struct _stat64 st;
    size_t sz = (_stat64(path, &st) == 0 && st.st_size > 0) ? (size_t)st.st_size : 0;
    if (sz == 0) { fclose(f); return grace_bytes_new(); }
    GraceBytes *b = grace_bytes_with_capacity((int64_t)sz);
    size_t got = fread(b->data, 1, sz, f);
    b->len = (int64_t)got;
    fclose(f);
    return b;
#else
    int fd = open(path, O_RDONLY);
    if (fd < 0) return grace_bytes_new();
    struct stat st;
    size_t sz = (fstat(fd, &st) == 0 && st.st_size > 0) ? (size_t)st.st_size : 0;
    if (sz == 0) { close(fd); return grace_bytes_new(); }
    GraceBytes *b = grace_bytes_with_capacity((int64_t)sz);
    size_t off = 0;
    while (off < sz) {
        ssize_t n = read(fd, b->data + off, sz - off);
        if (n <= 0) break;
        off += (size_t)n;
    }
    b->len = (int64_t)off;
    close(fd);
    return b;
#endif
}

int64_t grace_fs_write_text(const char *path, const char *content) {
    if (!path) return 0;
    if (!content) content = "";
    FILE *f = fopen(path, "wb");
    if (!f) return 0;
    size_t n = strlen(content);
    size_t w = fwrite(content, 1, n, f);
    fclose(f);
    return w == n ? 1 : 0;
}

int64_t grace_fs_write_bytes(const char *path, GraceBytes *content) {
    if (!path || !content) return 0;
    FILE *f = fopen(path, "wb");
    if (!f) return 0;
    size_t n = (size_t)content->len;
    size_t w = n > 0 ? fwrite(content->data, 1, n, f) : 0;
    fclose(f);
    return w == n ? 1 : 0;
}

int64_t grace_fs_exists(const char *path) {
    if (!path) return 0;
#ifdef _WIN32
    return _access(path, 0) == 0 ? 1 : 0;
#else
    return access(path, F_OK) == 0 ? 1 : 0;
#endif
}

int64_t grace_fs_file_size(const char *path) {
    if (!path) return -1;
#ifdef _WIN32
    struct _stat64 st;
    if (_stat64(path, &st) != 0) return -1;
    return (int64_t)st.st_size;
#else
    struct stat st;
    if (stat(path, &st) != 0) return -1;
    return (int64_t)st.st_size;
#endif
}

int64_t grace_fs_remove(const char *path) {
    if (!path) return 0;
#ifdef _WIN32
    return _unlink(path) == 0 ? 1 : 0;
#else
    return unlink(path) == 0 ? 1 : 0;
#endif
}

int64_t grace_time_now_ns(void) {
#ifdef _WIN32
    static LARGE_INTEGER freq = {0};
    if (freq.QuadPart == 0) QueryPerformanceFrequency(&freq);
    LARGE_INTEGER cnt;
    QueryPerformanceCounter(&cnt);
    if (freq.QuadPart <= 0) return 0;
    int64_t sec = cnt.QuadPart / freq.QuadPart;
    int64_t rem = cnt.QuadPart % freq.QuadPart;
    return sec * 1000000000LL + (rem * 1000000000LL) / freq.QuadPart;
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000000000LL + (int64_t)ts.tv_nsec;
#endif
}

int64_t grace_time_unix_sec(void) {
#ifdef _WIN32
    FILETIME ft;
    GetSystemTimeAsFileTime(&ft);
    uint64_t t = ((uint64_t)ft.dwHighDateTime << 32) | (uint64_t)ft.dwLowDateTime;
    if (t < 116444736000000000ULL) return 0;
    return (int64_t)((t - 116444736000000000ULL) / 10000000ULL);
#else
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (int64_t)ts.tv_sec;
#endif
}

int64_t grace_time_unix_ms(void) {
#ifdef _WIN32
    FILETIME ft;
    GetSystemTimeAsFileTime(&ft);
    uint64_t t = ((uint64_t)ft.dwHighDateTime << 32) | (uint64_t)ft.dwLowDateTime;
    if (t < 116444736000000000ULL) return 0;
    return (int64_t)((t - 116444736000000000ULL) / 10000ULL);
#else
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    return (int64_t)ts.tv_sec * 1000LL + (int64_t)(ts.tv_nsec / 1000000LL);
#endif
}

static void grace_gmtime_utc(int64_t unix_sec, struct tm *out) {
    time_t t = (time_t)unix_sec;
    memset(out, 0, sizeof(*out));
#ifdef _WIN32
    gmtime_s(out, &t);
#else
    gmtime_r(&t, out);
#endif
}

char *grace_time_format_iso8601(int64_t unix_sec) {
    struct tm tm_utc;
    grace_gmtime_utc(unix_sec, &tm_utc);
    char buf[32];
    int n = snprintf(buf, sizeof(buf), "%04d-%02d-%02dT%02d:%02d:%02dZ",
                     tm_utc.tm_year + 1900, tm_utc.tm_mon + 1, tm_utc.tm_mday,
                     tm_utc.tm_hour, tm_utc.tm_min, tm_utc.tm_sec);
    if (n < 0) n = 0;
    char *out = (char *)malloc((size_t)n + 1);
    memcpy(out, buf, (size_t)n);
    out[n] = '\0';
    return out;
}

char *grace_time_format_http_date(int64_t unix_sec) {
    static const char *DAYS[7] = {"Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"};
    static const char *MONS[12] = {"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"};
    struct tm tm_utc;
    grace_gmtime_utc(unix_sec, &tm_utc);
    char buf[64];
    int d = (tm_utc.tm_wday >= 0 && tm_utc.tm_wday < 7) ? tm_utc.tm_wday : 0;
    int m = (tm_utc.tm_mon >= 0 && tm_utc.tm_mon < 12) ? tm_utc.tm_mon : 0;
    int n = snprintf(buf, sizeof(buf), "%s, %02d %s %04d %02d:%02d:%02d GMT",
                     DAYS[d], tm_utc.tm_mday, MONS[m], tm_utc.tm_year + 1900,
                     tm_utc.tm_hour, tm_utc.tm_min, tm_utc.tm_sec);
    if (n < 0) n = 0;
    char *out = (char *)malloc((size_t)n + 1);
    memcpy(out, buf, (size_t)n);
    out[n] = '\0';
    return out;
}

void grace_time_sleep_ms(int64_t ms) {
    if (ms <= 0) return;
#ifdef _WIN32
    Sleep((DWORD)ms);
#else
    struct timespec req, rem;
    req.tv_sec = (time_t)(ms / 1000);
    req.tv_nsec = (long)((ms % 1000) * 1000000LL);
    while (nanosleep(&req, &rem) == -1 && errno == EINTR) {
        req = rem;
    }
#endif
}
