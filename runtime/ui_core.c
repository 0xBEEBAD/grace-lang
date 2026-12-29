/* ==========================================================================
 * runtime/ui_core.c — Grace Native Cross-Platform UI Engine (`std.ui`)
 *
 * Platform-agnostic core powering Linux (GDK 4 / GTK 4 + GSK + WebKitGTK 6.0),
 * macOS (AppKit + QuartzCore + CoreText + WKWebView), and deterministic Headless mode:
 *   - Order-independent, zero-parsing `Style` & packed `Color` builder engine
 *     (with built-in hover/active/focus/dark/light overrides and per-frame sweep)
 *   - Multi-pass Flexbox + CSS Grid + ZStack + Absolute layout engine with intrinsic text measurement
 *   - Fine-grained reactive Signal & StrSignal dependency graph with batched dirty commits
 *   - Keyed / ID-based retained element reconciler (preserves native widgets, focus, scroll, animations)
 *   - Display-refresh spring physics + cubic-bezier easing animation engine
 *   - Front-to-back hit-testing, scroll physics, slider drag, keyboard & WebView IPC dispatch
 *   - Retained high-DPI 2D vector Canvas draw list (`UiCanvas`)
 *   - Deterministic headless runner, event simulator & JSON layout inspector for `grace test`
 * ========================================================================== */

#include <math.h>
#if !defined(_WIN32) && !defined(__wasm__)
#include <dlfcn.h>
#endif

/* ---------- Helpers for f64 <-> i64 bitcast ABI & math ---------- */

static inline double nui_bits_to_f64(int64_t bits) {
    double d = 0.0;
    memcpy(&d, &bits, sizeof(double));
    return d;
}

static inline int64_t nui_f64_to_bits(double d) {
    int64_t bits = 0;
    memcpy(&bits, &d, sizeof(double));
    return bits;
}

static inline double nui_clampd(double v, double lo, double hi) {
    if (v < lo) return lo;
    if (v > hi) return hi;
    return v;
}

static inline double nui_fmaxd(double a, double b) { return a > b ? a : b; }
static inline double nui_fmind(double a, double b) { return a < b ? a : b; }
static inline double nui_fabsd(double a) { return a < 0.0 ? -a : a; }

static char *nui_strdup(const char *s) {
    if (!s) {
        char *z = (char *)malloc(1);
        z[0] = '\0';
        return z;
    }
    size_t n = strlen(s);
    char *out = (char *)malloc(n + 1);
    memcpy(out, s, n + 1);
    return out;
}

static int nui_streq(const char *a, const char *b) {
    if (!a) a = "";
    if (!b) b = "";
    return strcmp(a, b) == 0;
}

static int nui_starts_with(const char *s, const char *pfx) {
    if (!s || !pfx) return 0;
    size_t n = strlen(pfx);
    return strncmp(s, pfx, n) == 0;
}

/* ---------- GraceClosure safe invocation helpers ---------- */

typedef int64_t (*NuiFn0)(void *env);
typedef int64_t (*NuiFn1)(void *env, int64_t a0);
typedef int64_t (*NuiFn2)(void *env, int64_t a0, int64_t a1);

static int64_t nui_call_closure0(GraceClosure *cl) {
    if (!cl || !cl->fn) return 0;
    return ((NuiFn0)cl->fn)(cl->env);
}

static int64_t nui_call_closure1(GraceClosure *cl, int64_t a0) {
    if (!cl || !cl->fn) return 0;
    return ((NuiFn1)cl->fn)(cl->env, a0);
}

static int64_t nui_call_closure2(GraceClosure *cl, int64_t a0, int64_t a1) {
    if (!cl || !cl->fn) return 0;
    return ((NuiFn2)cl->fn)(cl->env, a0, a1);
}

static int64_t nui_call_fn_prop(GraceUiNode *node, const char *key, int64_t a0) {
    if (!node || !key) return 0;
    for (int64_t i = 0; i < node->fn_prop_len; i++) {
        if (strcmp(node->fn_props[i].key, key) == 0) {
            GraceClosure *cl = node->fn_props[i].closure;
            if (!cl || !cl->fn) return 0;
            if (node->fn_props[i].arity <= 0) return nui_call_closure0(cl);
            return nui_call_closure1(cl, a0);
        }
    }
    return 0;
}

static int nui_has_fn_prop(GraceUiNode *node, const char *key) {
    if (!node || !key) return 0;
    for (int64_t i = 0; i < node->fn_prop_len; i++) {
        if (strcmp(node->fn_props[i].key, key) == 0 && node->fn_props[i].closure) return 1;
    }
    return 0;
}

/* ---------- Packed Color Engine (`Color`) ---------- */

typedef struct NuiColor {
    float r, g, b, a;
    int set;
} NuiColor;

static inline NuiColor nui_rgba_f(float r, float g, float b, float a) {
    NuiColor c = { r, g, b, a, 1 };
    return c;
}

static inline NuiColor nui_hex_u32(uint32_t rgb, float a) {
    NuiColor c;
    c.r = (float)((rgb >> 16) & 0xFF) / 255.0f;
    c.g = (float)((rgb >> 8) & 0xFF) / 255.0f;
    c.b = (float)(rgb & 0xFF) / 255.0f;
    c.a = a;
    c.set = 1;
    return c;
}

/* Packed Color in int64_t: bit 32 = set flag, bits 24..31 = R, 16..23 = G, 8..15 = B, 0..7 = A */
static inline int64_t nui_color_pack_u8(int r, int g, int b, int a) {
    if (r < 0) r = 0; else if (r > 255) r = 255;
    if (g < 0) g = 0; else if (g > 255) g = 255;
    if (b < 0) b = 0; else if (b > 255) b = 255;
    if (a < 0) a = 0; else if (a > 255) a = 255;
    uint64_t v = ((uint64_t)1 << 32) | ((uint64_t)r << 24) | ((uint64_t)g << 16) | ((uint64_t)b << 8) | (uint64_t)a;
    return (int64_t)v;
}

static inline NuiColor nui_color_unpack(int64_t packed) {
    uint64_t v = (uint64_t)packed;
    if ((v & ((uint64_t)1 << 32)) == 0) {
        NuiColor empty = { 0.0f, 0.0f, 0.0f, 0.0f, 0 };
        return empty;
    }
    NuiColor c;
    c.r = (float)((v >> 24) & 0xFF) / 255.0f;
    c.g = (float)((v >> 16) & 0xFF) / 255.0f;
    c.b = (float)((v >> 8)  & 0xFF) / 255.0f;
    c.a = (float)(v & 0xFF) / 255.0f;
    c.set = 1;
    return c;
}

static int nui_hex_nibble(char ch) {
    if (ch >= '0' && ch <= '9') return ch - '0';
    if (ch >= 'a' && ch <= 'f') return 10 + (ch - 'a');
    if (ch >= 'A' && ch <= 'F') return 10 + (ch - 'A');
    return -1;
}

static int64_t nui_color_parse_str(const char *raw) {
    if (!raw) return 0;
    while (*raw == ' ' || *raw == '\t' || *raw == '\n' || *raw == '\r') raw++;
    if (!raw[0]) return 0;

    char buf[96];
    size_t len = strlen(raw);
    while (len > 0 && (raw[len - 1] == ' ' || raw[len - 1] == '\t' || raw[len - 1] == '\n' || raw[len - 1] == '\r')) {
        len--;
    }
    if (len == 0) return 0;
    if (len >= sizeof(buf)) len = sizeof(buf) - 1;
    memcpy(buf, raw, len);
    buf[len] = '\0';

    if (strcmp(buf, "transparent") == 0) return nui_color_pack_u8(0, 0, 0, 0);
    if (strcmp(buf, "white") == 0) return nui_color_pack_u8(255, 255, 255, 255);
    if (strcmp(buf, "black") == 0) return nui_color_pack_u8(0, 0, 0, 255);

    if (buf[0] == '#') {
        const char *h = buf + 1;
        size_t hl = strlen(h);
        if (hl == 3 || hl == 4) {
            int r = nui_hex_nibble(h[0]), g = nui_hex_nibble(h[1]), b = nui_hex_nibble(h[2]);
            int a = (hl == 4) ? nui_hex_nibble(h[3]) : 15;
            if (r >= 0 && g >= 0 && b >= 0 && a >= 0) {
                return nui_color_pack_u8(r * 17, g * 17, b * 17, a * 17);
            }
        } else if (hl == 6 || hl == 8) {
            int r0 = nui_hex_nibble(h[0]), r1 = nui_hex_nibble(h[1]);
            int g0 = nui_hex_nibble(h[2]), g1 = nui_hex_nibble(h[3]);
            int b0 = nui_hex_nibble(h[4]), b1 = nui_hex_nibble(h[5]);
            int a0 = (hl == 8) ? nui_hex_nibble(h[6]) : 15;
            int a1 = (hl == 8) ? nui_hex_nibble(h[7]) : 15;
            if (r0 >= 0 && r1 >= 0 && g0 >= 0 && g1 >= 0 && b0 >= 0 && b1 >= 0 && a0 >= 0 && a1 >= 0) {
                return nui_color_pack_u8((r0 << 4) | r1, (g0 << 4) | g1, (b0 << 4) | b1, (a0 << 4) | a1);
            }
        }
        return 0;
    }

    if (nui_starts_with(buf, "rgb(") || nui_starts_with(buf, "rgba(")) {
        const char *p = strchr(buf, '(');
        if (p) {
            double r = 0.0, g = 0.0, b = 0.0, a = 1.0;
            int cnt = sscanf(p + 1, " %lf , %lf , %lf , %lf", &r, &g, &b, &a);
            if (cnt >= 3) {
                int ai = (int)llround(nui_clampd(a, 0.0, 1.0) * 255.0);
                return nui_color_pack_u8((int)llround(r), (int)llround(g), (int)llround(b), ai);
            }
        }
    }
    return 0;
}

/* ---------- Style Model ---------- */

enum {
    NUI_DISPLAY_FLEX = 0,
    NUI_DISPLAY_GRID = 1,
    NUI_DISPLAY_NONE = 2
};

enum {
    NUI_DIR_COL   = 0,
    NUI_DIR_ROW   = 1,
    NUI_DIR_STACK = 2
};

enum {
    NUI_JUSTIFY_START   = 0,
    NUI_JUSTIFY_CENTER  = 1,
    NUI_JUSTIFY_END     = 2,
    NUI_JUSTIFY_BETWEEN = 3,
    NUI_JUSTIFY_AROUND  = 4,
    NUI_JUSTIFY_EVENLY  = 5
};

enum {
    NUI_ALIGN_STRETCH = 0,
    NUI_ALIGN_START   = 1,
    NUI_ALIGN_CENTER  = 2,
    NUI_ALIGN_END     = 3,
    NUI_ALIGN_AUTO    = 4
};

enum {
    NUI_DIM_AUTO = 0,
    NUI_DIM_PX   = 1,
    NUI_DIM_PCT  = 2
};

enum {
    NUI_OVERFLOW_VISIBLE = 0,
    NUI_OVERFLOW_HIDDEN  = 1,
    NUI_OVERFLOW_SCROLL  = 2
};

enum {
    NUI_POS_RELATIVE = 0,
    NUI_POS_ABSOLUTE = 1
};

enum {
    NUI_TEXT_LEFT   = 0,
    NUI_TEXT_CENTER = 1,
    NUI_TEXT_RIGHT  = 2
};

typedef struct NuiDim {
    int kind;
    double val;
} NuiDim;

typedef struct NuiClamp {
    float lo;
    float vw;
    float hi;
    uint8_t set;
} NuiClamp;

typedef struct NuiStyle {
    int display;
    int dir;
    int wrap;
    int justify;
    int align_items;
    int align_self;
    int grid_cols;
    int position;
    int has_top, has_right, has_bottom, has_left;
    double top, right, bottom, left;
    int z_index;
    int overflow_x, overflow_y;
    int cursor_pointer;
    int pointer_none;

    double flex_grow;
    double flex_shrink;
    NuiDim flex_basis;

    NuiDim w, h, min_w, max_w, min_h, max_h;
    double pad[4];    /* top, right, bottom, left */
    double margin[4]; /* top, right, bottom, left */
    double gap_x, gap_y;

    NuiColor bg;
    NuiColor grad_from;
    NuiColor grad_to;
    double grad_angle;
    int has_grad;

    NuiColor border_color;
    double border_w[4]; /* top, right, bottom, left */
    double radius;
    int radius_full;

    int has_shadow;
    double shadow_x, shadow_y, shadow_blur, shadow_spread;
    NuiColor shadow_color;

    double opacity;
    double scale;
    double translate_x, translate_y;
    double rotate_deg;

    NuiColor color;
    double font_size;
    int font_size_set;
    int font_weight;
    int font_weight_set;
    int font_mono;
    int font_mono_set;
    int text_align;
    int text_align_set;
    double line_height;
    int line_height_set;
    double letter_spacing;
    int letter_spacing_set;
    int truncate;

    double transition_ms;
    int use_spring;
    double spring_stiffness;
    double spring_damping;

    NuiClamp fs_clamp;
    NuiClamp px_clamp;
    NuiClamp pt_clamp;
    NuiClamp pb_clamp;
    NuiClamp gap_clamp;
    double ml_em;
    int ml_em_set;
    double sticky_top;
    int sticky_set;
} NuiStyle;

/* ---------- Immutable Order-Independent Style Builder (`Style`) ---------- */

enum {
    NUI_SB_HIDDEN        = 0,
    NUI_SB_DIR           = 1,
    NUI_SB_WRAP          = 2,
    NUI_SB_JUSTIFY       = 3,
    NUI_SB_ALIGN_ITEMS   = 4,
    NUI_SB_ALIGN_SELF    = 5,
    NUI_SB_POSITION      = 6,
    NUI_SB_TOP           = 7,
    NUI_SB_RIGHT         = 8,
    NUI_SB_BOTTOM        = 9,
    NUI_SB_LEFT          = 10,
    NUI_SB_Z_INDEX       = 11,
    NUI_SB_OVERFLOW      = 12,
    NUI_SB_CURSOR_PTR    = 13,
    NUI_SB_POINTER_NONE  = 14,
    NUI_SB_FLEX_GROW     = 15,
    NUI_SB_FLEX_SHRINK   = 16,
    NUI_SB_FLEX_BASIS    = 17,
    NUI_SB_W             = 18,
    NUI_SB_H             = 19,
    NUI_SB_MIN_W         = 20,
    NUI_SB_MAX_W         = 21,
    NUI_SB_MIN_H         = 22,
    NUI_SB_MAX_H         = 23,
    NUI_SB_PT            = 24,
    NUI_SB_PR            = 25,
    NUI_SB_PB            = 26,
    NUI_SB_PL            = 27,
    NUI_SB_MT            = 28,
    NUI_SB_MR            = 29,
    NUI_SB_MB            = 30,
    NUI_SB_ML            = 31,
    NUI_SB_GAP_X         = 32,
    NUI_SB_GAP_Y         = 33,
    NUI_SB_BG            = 34,
    NUI_SB_GRAD          = 35,
    NUI_SB_COLOR         = 36,
    NUI_SB_RADIUS        = 37,
    NUI_SB_BORDER_T      = 38,
    NUI_SB_BORDER_R      = 39,
    NUI_SB_BORDER_B      = 40,
    NUI_SB_BORDER_L      = 41,
    NUI_SB_BORDER_COLOR  = 42,
    NUI_SB_SHADOW        = 43,
    NUI_SB_FONT_SIZE     = 44,
    NUI_SB_FONT_WEIGHT   = 45,
    NUI_SB_FONT_MONO     = 46,
    NUI_SB_TEXT_ALIGN    = 47,
    NUI_SB_TRUNCATE      = 48,
    NUI_SB_OPACITY       = 49,
    NUI_SB_SCALE         = 50,
    NUI_SB_TRANSLATE     = 51,
    NUI_SB_ROTATE        = 52,
    NUI_SB_TRANSITION    = 53,
    NUI_SB_SPRING        = 54,
    NUI_SB_LETTER_SPACING = 55,
    NUI_SB_LINE_HEIGHT   = 56,
    NUI_SB_FS_CLAMP      = 57,
    NUI_SB_PX_CLAMP      = 58,
    NUI_SB_PT_CLAMP      = 59,
    NUI_SB_PB_CLAMP      = 60,
    NUI_SB_GAP_CLAMP     = 61,
    NUI_SB_ML_EM         = 62,
    NUI_SB_STICKY        = 63
};

#define NUI_SM(b) ((uint64_t)1ULL << (b))

enum {
    NUI_ST_HOVER        = 0,
    NUI_ST_ACTIVE       = 1,
    NUI_ST_FOCUS        = 2,
    NUI_ST_DARK         = 3,
    NUI_ST_LIGHT        = 4,
    NUI_ST_DARK_HOVER   = 5,
    NUI_ST_DARK_ACTIVE  = 6,
    NUI_ST_DARK_FOCUS   = 7,
    NUI_ST_LIGHT_HOVER  = 8,
    NUI_ST_LIGHT_ACTIVE = 9,
    NUI_ST_LIGHT_FOCUS  = 10,
    NUI_ST_COUNT        = 11
};

typedef struct NuiStyleBase {
    uint64_t mask;
    uint8_t hidden;
    uint8_t dir;
    uint8_t wrap;
    uint8_t justify;
    uint8_t align_items;
    uint8_t align_self;
    uint8_t position;
    uint8_t overflow_mode;
    uint8_t cursor_pointer;
    uint8_t pointer_none;
    uint8_t radius_full;
    uint8_t shadow_mode; /* 0=none, 1=sm, 2=md, 3=lg, 4=custom */
    uint8_t font_mono;
    uint8_t text_align;
    uint8_t truncate;
    uint8_t use_spring;
    int32_t z_index;
    int32_t font_weight;

    uint8_t flex_basis_kind;
    uint8_t w_kind, h_kind, min_w_kind, max_w_kind, min_h_kind, max_h_kind;
    float flex_grow, flex_shrink, flex_basis_val;
    float w_val, h_val, min_w_val, max_w_val, min_h_val, max_h_val;
    float top, right, bottom, left;
    float pad[4];
    float margin[4];
    float gap_x, gap_y;
    float grad_angle;
    float border_w[4];
    float radius;
    float shadow_x, shadow_y, shadow_blur;
    float font_size;
    float letter_spacing;
    float line_height;
    float opacity;
    float scale;
    float translate_x, translate_y;
    float rotate_deg;
    float transition_ms;
    float spring_stiffness, spring_damping;

    int64_t bg;
    int64_t grad_from;
    int64_t grad_to;
    int64_t color;
    int64_t border_color;
    int64_t shadow_color;

    NuiClamp fs_clamp;
    NuiClamp px_clamp;
    NuiClamp pt_clamp;
    NuiClamp pb_clamp;
    NuiClamp gap_clamp;
    float ml_em;
    float sticky_top;
} NuiStyleBase;

typedef struct NuiStyleSpec {
    NuiStyleBase base;
    NuiStyleBase *states[NUI_ST_COUNT];
} NuiStyleSpec;

static void nui_style_spec_destroy(NuiStyleSpec *spec) {
    if (!spec) return;
    for (int i = 0; i < NUI_ST_COUNT; i++) {
        free(spec->states[i]);
        spec->states[i] = NULL;
    }
    spec->base.mask = 0;
}

static void nui_style_spec_copy_into(NuiStyleSpec *dst, const NuiStyleSpec *src) {
    nui_style_spec_destroy(dst);
    if (!src) {
        memset(dst, 0, sizeof(*dst));
        return;
    }
    dst->base = src->base;
    for (int i = 0; i < NUI_ST_COUNT; i++) {
        if (src->states[i]) {
            dst->states[i] = (NuiStyleBase *)malloc(sizeof(NuiStyleBase));
            *dst->states[i] = *src->states[i];
        } else {
            dst->states[i] = NULL;
        }
    }
}

static void nui_style_base_merge(NuiStyleBase *dst, const NuiStyleBase *src) {
    if (!dst || !src || src->mask == 0) return;
    uint64_t m = src->mask;
    if (m & NUI_SM(NUI_SB_HIDDEN))       dst->hidden = src->hidden;
    if (m & NUI_SM(NUI_SB_DIR))          dst->dir = src->dir;
    if (m & NUI_SM(NUI_SB_WRAP))         dst->wrap = src->wrap;
    if (m & NUI_SM(NUI_SB_JUSTIFY))      dst->justify = src->justify;
    if (m & NUI_SM(NUI_SB_ALIGN_ITEMS))  dst->align_items = src->align_items;
    if (m & NUI_SM(NUI_SB_ALIGN_SELF))   dst->align_self = src->align_self;
    if (m & NUI_SM(NUI_SB_POSITION))     dst->position = src->position;
    if (m & NUI_SM(NUI_SB_TOP))          dst->top = src->top;
    if (m & NUI_SM(NUI_SB_RIGHT))        dst->right = src->right;
    if (m & NUI_SM(NUI_SB_BOTTOM))       dst->bottom = src->bottom;
    if (m & NUI_SM(NUI_SB_LEFT))         dst->left = src->left;
    if (m & NUI_SM(NUI_SB_Z_INDEX))      dst->z_index = src->z_index;
    if (m & NUI_SM(NUI_SB_OVERFLOW))     dst->overflow_mode = src->overflow_mode;
    if (m & NUI_SM(NUI_SB_CURSOR_PTR))   dst->cursor_pointer = src->cursor_pointer;
    if (m & NUI_SM(NUI_SB_POINTER_NONE)) dst->pointer_none = src->pointer_none;
    if (m & NUI_SM(NUI_SB_FLEX_GROW))    dst->flex_grow = src->flex_grow;
    if (m & NUI_SM(NUI_SB_FLEX_SHRINK))  dst->flex_shrink = src->flex_shrink;
    if (m & NUI_SM(NUI_SB_FLEX_BASIS))   { dst->flex_basis_kind = src->flex_basis_kind; dst->flex_basis_val = src->flex_basis_val; }
    if (m & NUI_SM(NUI_SB_W))            { dst->w_kind = src->w_kind; dst->w_val = src->w_val; }
    if (m & NUI_SM(NUI_SB_H))            { dst->h_kind = src->h_kind; dst->h_val = src->h_val; }
    if (m & NUI_SM(NUI_SB_MIN_W))        { dst->min_w_kind = src->min_w_kind; dst->min_w_val = src->min_w_val; }
    if (m & NUI_SM(NUI_SB_MAX_W))        { dst->max_w_kind = src->max_w_kind; dst->max_w_val = src->max_w_val; }
    if (m & NUI_SM(NUI_SB_MIN_H))        { dst->min_h_kind = src->min_h_kind; dst->min_h_val = src->min_h_val; }
    if (m & NUI_SM(NUI_SB_MAX_H))        { dst->max_h_kind = src->max_h_kind; dst->max_h_val = src->max_h_val; }
    if (m & NUI_SM(NUI_SB_PT))           dst->pad[0] = src->pad[0];
    if (m & NUI_SM(NUI_SB_PR))           dst->pad[1] = src->pad[1];
    if (m & NUI_SM(NUI_SB_PB))           dst->pad[2] = src->pad[2];
    if (m & NUI_SM(NUI_SB_PL))           dst->pad[3] = src->pad[3];
    if (m & NUI_SM(NUI_SB_MT))           dst->margin[0] = src->margin[0];
    if (m & NUI_SM(NUI_SB_MR))           dst->margin[1] = src->margin[1];
    if (m & NUI_SM(NUI_SB_MB))           dst->margin[2] = src->margin[2];
    if (m & NUI_SM(NUI_SB_ML))           dst->margin[3] = src->margin[3];
    if (m & NUI_SM(NUI_SB_GAP_X))        dst->gap_x = src->gap_x;
    if (m & NUI_SM(NUI_SB_GAP_Y))        dst->gap_y = src->gap_y;
    if (m & NUI_SM(NUI_SB_BG))           { dst->bg = src->bg; dst->mask &= ~NUI_SM(NUI_SB_GRAD); }
    if (m & NUI_SM(NUI_SB_GRAD))         { dst->grad_angle = src->grad_angle; dst->grad_from = src->grad_from; dst->grad_to = src->grad_to; dst->mask &= ~NUI_SM(NUI_SB_BG); }
    if (m & NUI_SM(NUI_SB_COLOR))        dst->color = src->color;
    if (m & NUI_SM(NUI_SB_RADIUS))       { dst->radius = src->radius; dst->radius_full = src->radius_full; }
    if (m & NUI_SM(NUI_SB_BORDER_T))     dst->border_w[0] = src->border_w[0];
    if (m & NUI_SM(NUI_SB_BORDER_R))     dst->border_w[1] = src->border_w[1];
    if (m & NUI_SM(NUI_SB_BORDER_B))     dst->border_w[2] = src->border_w[2];
    if (m & NUI_SM(NUI_SB_BORDER_L))     dst->border_w[3] = src->border_w[3];
    if (m & NUI_SM(NUI_SB_BORDER_COLOR)) dst->border_color = src->border_color;
    if (m & NUI_SM(NUI_SB_SHADOW))       { dst->shadow_mode = src->shadow_mode; dst->shadow_x = src->shadow_x; dst->shadow_y = src->shadow_y; dst->shadow_blur = src->shadow_blur; dst->shadow_color = src->shadow_color; }
    if (m & NUI_SM(NUI_SB_FONT_SIZE))    dst->font_size = src->font_size;
    if (m & NUI_SM(NUI_SB_FONT_WEIGHT))  dst->font_weight = src->font_weight;
    if (m & NUI_SM(NUI_SB_FONT_MONO))    dst->font_mono = src->font_mono;
    if (m & NUI_SM(NUI_SB_LETTER_SPACING)) dst->letter_spacing = src->letter_spacing;
    if (m & NUI_SM(NUI_SB_LINE_HEIGHT))  dst->line_height = src->line_height;
    if (m & NUI_SM(NUI_SB_TEXT_ALIGN))   dst->text_align = src->text_align;
    if (m & NUI_SM(NUI_SB_TRUNCATE))     dst->truncate = src->truncate;
    if (m & NUI_SM(NUI_SB_OPACITY))      dst->opacity = src->opacity;
    if (m & NUI_SM(NUI_SB_SCALE))        dst->scale = src->scale;
    if (m & NUI_SM(NUI_SB_TRANSLATE))    { dst->translate_x = src->translate_x; dst->translate_y = src->translate_y; }
    if (m & NUI_SM(NUI_SB_ROTATE))       dst->rotate_deg = src->rotate_deg;
    if (m & NUI_SM(NUI_SB_TRANSITION))   dst->transition_ms = src->transition_ms;
    if (m & NUI_SM(NUI_SB_SPRING))       { dst->use_spring = src->use_spring; dst->spring_stiffness = src->spring_stiffness; dst->spring_damping = src->spring_damping; }
    if (m & NUI_SM(NUI_SB_FS_CLAMP))     dst->fs_clamp = src->fs_clamp;
    if (m & NUI_SM(NUI_SB_PX_CLAMP))     dst->px_clamp = src->px_clamp;
    if (m & NUI_SM(NUI_SB_PT_CLAMP))     dst->pt_clamp = src->pt_clamp;
    if (m & NUI_SM(NUI_SB_PB_CLAMP))     dst->pb_clamp = src->pb_clamp;
    if (m & NUI_SM(NUI_SB_GAP_CLAMP))    dst->gap_clamp = src->gap_clamp;
    if (m & NUI_SM(NUI_SB_ML_EM))        dst->ml_em = src->ml_em;
    if (m & NUI_SM(NUI_SB_STICKY))       dst->sticky_top = src->sticky_top;
    dst->mask |= m;
}

typedef enum NuiKind {
    NUI_KIND_BOX = 0,
    NUI_KIND_TEXT,
    NUI_KIND_BUTTON,
    NUI_KIND_SCROLL,
    NUI_KIND_INPUT,
    NUI_KIND_TEXTAREA,
    NUI_KIND_CHECKBOX,
    NUI_KIND_SWITCH,
    NUI_KIND_SLIDER,
    NUI_KIND_PROGRESS,
    NUI_KIND_IMAGE,
    NUI_KIND_CANVAS,
    NUI_KIND_WEBVIEW,
    NUI_KIND_DIVIDER,
    NUI_KIND_LINK
} NuiKind;

/* ---------- Canvas 2D Vector Draw Command List ---------- */

typedef enum NuiCanvasOp {
    NUI_COP_CLEAR = 0,
    NUI_COP_FILL_RECT,
    NUI_COP_STROKE_RECT,
    NUI_COP_FILL_RRECT,
    NUI_COP_STROKE_RRECT,
    NUI_COP_FILL_CIRCLE,
    NUI_COP_STROKE_CIRCLE,
    NUI_COP_LINE,
    NUI_COP_FILL_GRAD_RECT,
    NUI_COP_FILL_TEXT,
    NUI_COP_BEGIN_PATH,
    NUI_COP_MOVE_TO,
    NUI_COP_LINE_TO,
    NUI_COP_CLOSE_PATH,
    NUI_COP_FILL_PATH,
    NUI_COP_STROKE_PATH,
    NUI_COP_SAVE,
    NUI_COP_RESTORE,
    NUI_COP_TRANSLATE,
    NUI_COP_SCALE,
    NUI_COP_ROTATE
} NuiCanvasOp;

typedef struct NuiCanvasCmd {
    NuiCanvasOp op;
    double a, b, c, d, e, f;
    NuiColor col1;
    NuiColor col2;
    char *text;
} NuiCanvasCmd;

typedef struct NuiCanvas {
    double width;
    double height;
    NuiCanvasCmd *cmds;
    int cmd_len;
    int cmd_cap;
} NuiCanvas;

static void nui_canvas_reset(NuiCanvas *cv, double w, double h) {
    for (int i = 0; i < cv->cmd_len; i++) {
        free(cv->cmds[i].text);
    }
    cv->cmd_len = 0;
    cv->width = w;
    cv->height = h;
}

static void nui_canvas_destroy(NuiCanvas *cv) {
    for (int i = 0; i < cv->cmd_len; i++) free(cv->cmds[i].text);
    free(cv->cmds);
    cv->cmds = NULL;
    cv->cmd_len = cv->cmd_cap = 0;
}

static NuiCanvasCmd *nui_canvas_push(NuiCanvas *cv, NuiCanvasOp op) {
    if (cv->cmd_len >= cv->cmd_cap) {
        cv->cmd_cap = cv->cmd_cap ? cv->cmd_cap * 2 : 32;
        cv->cmds = (NuiCanvasCmd *)realloc(cv->cmds, (size_t)cv->cmd_cap * sizeof(NuiCanvasCmd));
    }
    NuiCanvasCmd *cmd = &cv->cmds[cv->cmd_len++];
    memset(cmd, 0, sizeof(*cmd));
    cmd->op = op;
    return cmd;
}

/* ---------- Events ---------- */

typedef struct NuiEvent {
    char kind[32];
    char target_id[128];
    char key[64];
    char *text;
    double x, y, dx, dy;
    int64_t mods;
} NuiEvent;

/* ---------- Animated Property Channel ---------- */

typedef struct NuiAnimVal {
    double cur;
    double start;
    double target;
    double vel;
    double elapsed_ms;
    double duration_ms;
    int active;
    int spring;
    double stiffness;
    double damping;
    int inited;
} NuiAnimVal;

static void nui_anim_set_target(NuiAnimVal *av, double target, double dur_ms, int spring, double stiff, double damp) {
    if (!av->inited) {
        av->cur = av->start = av->target = target;
        av->vel = 0.0;
        av->active = 0;
        av->inited = 1;
        return;
    }
    if (nui_fabsd(av->target - target) < 1e-4) return;
    if (dur_ms <= 0.0 && !spring) {
        av->cur = av->start = av->target = target;
        av->vel = 0.0;
        av->active = 0;
        return;
    }
    av->start = av->cur;
    av->target = target;
    av->elapsed_ms = 0.0;
    av->duration_ms = dur_ms > 0.0 ? dur_ms : 180.0;
    av->spring = spring;
    av->stiffness = stiff > 0.0 ? stiff : 280.0;
    av->damping = damp > 0.0 ? damp : 24.0;
    av->active = 1;
}

static int nui_anim_step(NuiAnimVal *av, double dt_ms) {
    if (!av->active) return 0;
    if (av->spring) {
        /* Sub-step semi-implicit Euler spring integration for rock-solid stability */
        double dt = nui_fmind(dt_ms, 50.0) / 1000.0;
        int steps = (dt > 0.008) ? 2 : 1;
        double h = dt / (double)steps;
        for (int s = 0; s < steps; s++) {
            double disp = av->cur - av->target;
            double force = -av->stiffness * disp - av->damping * av->vel;
            av->vel += force * h;
            av->cur += av->vel * h;
        }
        if (nui_fabsd(av->cur - av->target) < 0.002 && nui_fabsd(av->vel) < 0.01) {
            av->cur = av->target;
            av->vel = 0.0;
            av->active = 0;
        }
        return 1;
    }
    av->elapsed_ms += dt_ms;
    double t = av->duration_ms > 0.0 ? (av->elapsed_ms / av->duration_ms) : 1.0;
    if (t >= 1.0) {
        av->cur = av->target;
        av->active = 0;
        return 1;
    }
    /* Smooth cubic ease-out: 1 - (1 - t)^3 */
    double inv = 1.0 - t;
    double ease = 1.0 - inv * inv * inv;
    av->cur = av->start + (av->target - av->start) * ease;
    return 1;
}

/* ---------- Retained Element Tree ---------- */

typedef struct NuiWindow NuiWindow;
typedef struct NuiApp NuiApp;
typedef struct NuiRouter NuiRouter;

typedef struct NuiElem {
    uint64_t uid;
    NuiKind kind;
    char *tag;
    char *id;
    char *key;
    char *text;
    char *value;
    char *placeholder;
    char *url;
    char *html;
    char *src;
    char *aria_label;
    char *href;
    char *target;

    int disabled;
    int checked;
    int is_password;
    int is_external;
    int webview_nav_gen;
    char *last_loaded_url;
    char *last_loaded_html;

    double slider_min;
    double slider_max;
    double slider_val;
    double progress_val;

    GraceUiNode *source;
    NuiStyleSpec style_spec;
    int has_style_spec;
    NuiStyle style;

    /* Computed layout geometry */
    double x, y, w, h;
    double abs_x, abs_y;
    double content_w, content_h;
    double scroll_x, scroll_y;
    uint32_t scroll_gen;
    double text_w, text_h;

    /* Interactive states */
    int hovered;
    int pressed;
    int focused;

    /* Animated channels */
    NuiAnimVal a_bg_r, a_bg_g, a_bg_b, a_bg_a;
    NuiAnimVal a_bd_r, a_bd_g, a_bd_b, a_bd_a;
    NuiAnimVal a_fg_r, a_fg_g, a_fg_b, a_fg_a;
    NuiAnimVal a_opacity;
    NuiAnimVal a_scale;
    NuiAnimVal a_tx, a_ty, a_rot;
    NuiAnimVal a_radius;
    NuiAnimVal a_thumb; /* Switch/Progress/Checkbox animation [0..1] */

    /* Native platform hosted widget (GtkEntry/GtkTextView/WebKitWebView or NSTextField/WKWebView) */
    void *native_widget;
    void *native_aux;
    int native_kind;

    /* Canvas drawing commands (for NUI_KIND_CANVAS) */
    NuiCanvas canvas;

    struct NuiElem *parent;
    struct NuiElem **children;
    int child_len;
    int child_cap;
} NuiElem;

/* ---------- Reactive Signals & Timers ---------- */

typedef struct NuiSignalSub {
    NuiWindow *win;
    GraceClosure *cb;
    int is_str;
} NuiSignalSub;

typedef struct NuiSignal {
    int is_str;
    int64_t i_val;
    char *s_val;
    NuiSignalSub *subs;
    int sub_len;
    int sub_cap;
} NuiSignal;

typedef struct NuiTimer {
    int64_t id;
    int64_t interval_ms;
    int64_t accum_ms;
    int repeating;
    int cancelled;
    GraceClosure *cb;
    NuiApp *app;
    void *plat_handle;
} NuiTimer;

/* ---------- Declarative Universal Route Tree Structures ---------- */

enum {
    NUI_RK_LAYOUT = 0,
    NUI_RK_INDEX  = 1,
    NUI_RK_SCREEN = 2,
    NUI_RK_TABS   = 3,
    NUI_RK_STACK  = 4
};

enum {
    NUI_PRES_PUSH    = 0,
    NUI_PRES_REPLACE = 1,
    NUI_PRES_MODAL   = 2,
    NUI_PRES_SHEET   = 3
};

#define NUI_ROUTE_MAX_DEPTH  32
#define NUI_ROUTE_MAX_PARAMS 32

typedef struct NuiRoute {
    int kind;
    char *id;
    char *path;
    char *title;
    GraceClosure *title_fn;
    char *description;
    GraceClosure *description_fn;
    int64_t status;
    int presentation;

    GraceClosure *view_cb;
    GraceClosure *pending_cb;
    GraceClosure *error_cb;
    GraceClosure *not_found_cb;
    GraceClosure *before_load_cb;
    GraceClosure *loader_cb;
    int64_t stale_ms;

    char **prerender_params;
    int prerender_param_len;
    int prerender_param_cap;

    char **prerender_paths;
    int prerender_path_len;
    int prerender_path_cap;

    /* Tab metadata when attached via `.tab(id, label, icon, child)` */
    char *tab_id;
    char *tab_label;
    char *tab_icon;

    struct NuiRoute *parent;
    struct NuiRoute **children;
    int child_len;
    int child_cap;
} NuiRoute;

typedef struct NuiRouteParam {
    char *key;
    char *val;
} NuiRouteParam;

typedef struct NuiRouteMatch {
    NuiRoute *chain[NUI_ROUTE_MAX_DEPTH];
    int depth;
    int matched;
    NuiRouteParam params[NUI_ROUTE_MAX_PARAMS];
    int param_len;
} NuiRouteMatch;

typedef struct NuiLoaderEntry {
    NuiRoute *route;
    char *cache_key;
    char *data;
    char *error;
    int state;        /* 0=idle, 1=pending, 2=ready, 3=error */
    int hydrated_once;
    int64_t updated_ms;
    uint64_t load_gen;
} NuiLoaderEntry;

typedef struct NuiTabState {
    NuiRoute *tab_route;
    char *tab_id;
    char *last_url;
} NuiTabState;

typedef struct NuiRouteCtx {
    NuiRouter *router;
    NuiRoute *route;
    int level;
    NuiRouteMatch *match;
    int is_bg_render;

    char *path;
    char *full_path;
    char *query;
    char *hash;
    NuiRouteParam params[NUI_ROUTE_MAX_PARAMS];
    int param_len;

    char *cache_key;
    char *override_error;
    uint64_t load_gen;
    int allow_redirect;
    char *redirect_url;
    int is_loader_ctx;
    int is_preload;
} NuiRouteCtx;

struct NuiRouter {
    char *full_url;
    char *path;
    char *query;
    char *hash;

    char **history;
    double *hist_sx;
    double *hist_sy;
    int hist_len;
    int hist_cap;
    int hist_idx;

    char **routes;
    int route_len;
    int route_cap;

    NuiSignalSub *subs;
    int sub_len;
    int sub_cap;

    uint64_t nav_gen;
    uint64_t load_gen;

    /* Declarative route tree state */
    NuiRoute *root_route;
    NuiWindow *attached_win;
    GraceClosure mount_cl;
    GraceClosure dismiss_cl;
    GraceClosure noop_cl;

    NuiRouteMatch cur_match;
    NuiRouteMatch bg_match;
    char *bg_full_url;
    int modal_opened_via_push;
    char *active_tab_id;
    char *last_redirect_url;

    int preload_mode; /* 0=off, 1=intent */
    int ssg_collected;

    int pending_scroll_restore;
    double pending_scroll_x;
    double pending_scroll_y;

    NuiLoaderEntry *loaders;
    int loader_len;
    int loader_cap;

    NuiTabState *tab_states;
    int tab_state_len;
    int tab_state_cap;

    NuiRouteCtx **live_ctxs;
    int live_ctx_len;
    int live_ctx_cap;
};

struct NuiWindow {
    NuiApp *app;
    char *title;
    char *description;
    int64_t http_status;
    NuiRouter *router;
    int64_t width;
    int64_t height;
    int64_t min_w, min_h;
    int64_t max_w, max_h;
    double scale;
    int resizable;
    int decorated;
    int titlebar_style; /* 0=default, 1=unified, 2=hidden */
    int theme_override; /* 0=system, 1=dark, 2=light */
    int closed;
    int dirty;
    int layout_dirty;
    int headless;
    int64_t render_count;

    GraceClosure *render_cb;
    GraceClosure *on_key_cb;
    GraceClosure *on_close_cb;

    NuiElem *root;
    NuiElem *hovered_el;
    NuiElem *pressed_el;
    NuiElem *focused_el;
    NuiElem *dragging_slider;

    void *plat_win;
    void *plat_view;
    void *plat_aux;
    int anim_tick_active;

    NuiStyleSpec **frame_styles;
    int frame_style_len;
    int frame_style_cap;
};

typedef struct NuiFetchReq {
    int64_t id;
    GraceClosure *cb;
    int done;
    int dispatched;
    int64_t status;
    char *body;
    NuiApp *app;
    char *method;
    char *url;
    char *req_body;
    char *ctype;
} NuiFetchReq;

struct NuiApp {
    char *name;
    int theme_override; /* 0=system, 1=dark, 2=light */
    int running;
    int headless_only;
    int plat_inited;
    int64_t next_timer_id;

    NuiWindow **windows;
    int win_len;
    int win_cap;

    NuiTimer **timers;
    int timer_len;
    int timer_cap;

    char **ssr_keys;
    char **ssr_vals;
    int ssr_len;
    int ssr_cap;
    GraceClosure *on_ssr_cb;

    char *api_base;
    void *active_server;

    NuiFetchReq **fetches;
    int fetch_len;
    int fetch_cap;
    int64_t next_fetch_id;
    int64_t fetch_drain_timer_id;
    GraceClosure fetch_drain_cl;

    char *headless_clipboard;
    NuiRouter *router;
    void *plat_app;
};

/* ---------- Global Reactive Context ---------- */

static NuiWindow *g_nui_tracking_win = NULL;
static int g_nui_batch_depth = 0;
static int g_nui_batch_dirty = 0;
static uint64_t g_nui_next_uid = 1;
static NuiApp *g_nui_active_app = NULL;
static NuiRouter *g_nui_active_router = NULL;
static int g_nui_ssr_active = 0;

static void nui_router_apply(NuiRouter *r, const char *raw_url, int mode);
static int nui_is_ssr_mode(void);
static void nui_app_deliver_fetch(NuiApp *app, int64_t req_id, int64_t status, const char *body);
static void nui_app_flush_dirty_windows(NuiApp *app);
void grace_nui_app_set_ssr_data(void *app_p, const char *key, const char *val);
char *grace_nui_app_get_ssr_data(void *app_p, const char *key);
int64_t grace_nui_app_has_ssr_data(void *app_p, const char *key);
void grace_nui_app_clear_ssr_data(void *app_p);
void *grace_nui_router_render_view(void *rp);
void grace_nui_router_preload(void *rp, const char *url);
void grace_nui_router_dismiss(void *rp);
static void nui_router_sync_route_tree(NuiRouter *r, int allow_loaders, int nav_mode, const char *prev_full_url, int prev_was_modal);
static void nui_router_sync_meta(NuiRouter *r);
static void nui_router_collect_ssg_routes(NuiRouter *r);
static void nui_router_clear_loader_cache(NuiRouter *r);
static NuiElem *nui_find_primary_scroll(NuiElem *el);
int64_t grace_nui_app_prerender(void *app_p, const char *out_dir, const char *js_url, const char *wasm_url);
int64_t grace_nui_app_serve(void *app_p, int64_t port, const char *static_dir);

#ifdef __wasm__
static char *nui_web_get_location(void);
static void nui_web_history_push(const char *url);
static void nui_web_history_replace(const char *url);
static void nui_web_history_go(int delta);
static void nui_web_set_meta(const char *name, const char *val);
static void nui_web_fetch(int32_t req_id, const char *method, const char *url, const char *body, const char *ctype);
static char *nui_web_get_ssr_data(const char *key);
static int nui_web_has_ssr_data(const char *key);
#endif

/* ---------- Platform Backend Forward Hooks ---------- */

enum {
    NUI_WV_LOAD_URL   = 1,
    NUI_WV_LOAD_HTML  = 2,
    NUI_WV_EVAL_JS    = 3,
    NUI_WV_GO_BACK    = 4,
    NUI_WV_GO_FORWARD = 5,
    NUI_WV_RELOAD     = 6
};

static const char *nui_plat_name(void);
static int nui_plat_webview_available(void);
static int nui_plat_app_init(NuiApp *app);
static int nui_plat_app_run(NuiApp *app);
static void nui_plat_app_quit(NuiApp *app);
static int nui_plat_is_dark(NuiApp *app);
static char *nui_plat_clipboard_get(NuiApp *app);
static void nui_plat_clipboard_set(NuiApp *app, const char *text);
static int nui_plat_open_url(const char *url);
#if defined(__linux__) || defined(__APPLE__) || defined(__wasm__)
static void nui_plat_win_create(NuiWindow *win);
#endif
static void nui_plat_win_update_meta(NuiWindow *win);
static void nui_plat_win_request_redraw(NuiWindow *win);
static void nui_plat_win_ensure_anim(NuiWindow *win);
static void nui_plat_win_close(NuiWindow *win);
static void nui_plat_win_sync_natives(NuiWindow *win);
static void nui_plat_destroy_native(NuiWindow *win, NuiElem *el);
static void nui_plat_measure_text(NuiWindow *win, const char *text, double font_size, int weight, int mono, double letter_spacing, double line_height, double max_w, double *out_w, double *out_h);
static void nui_plat_webview_cmd(NuiWindow *win, NuiElem *el, int cmd, const char *a, const char *b);
static char *nui_plat_file_dialog(NuiWindow *win, int save_mode, const char *title, const char *arg);
static int nui_plat_win_screenshot(NuiWindow *win, const char *path);
static void nui_plat_schedule_timer(NuiApp *app, NuiTimer *t);
static void nui_plat_cancel_timer(NuiApp *app, NuiTimer *t);

/* Fallback stubs for non-Linux / non-macOS / non-WASM targets (e.g. Windows cross-compile) */
#if !defined(__linux__) && !defined(__APPLE__) && !defined(__wasm__)
static const char *nui_plat_name(void) { return "headless"; }
static int nui_plat_webview_available(void) { return 0; }
static int nui_plat_app_init(NuiApp *app) { (void)app; return 0; }
static int nui_plat_app_run(NuiApp *app) { (void)app; return 0; }
static void nui_plat_app_quit(NuiApp *app) { (void)app; }
static int nui_plat_is_dark(NuiApp *app) { (void)app; return 1; }
static char *nui_plat_clipboard_get(NuiApp *app) { return nui_strdup(app && app->headless_clipboard ? app->headless_clipboard : ""); }
static void nui_plat_clipboard_set(NuiApp *app, const char *text) { if (app) { free(app->headless_clipboard); app->headless_clipboard = nui_strdup(text); } }
static int nui_plat_open_url(const char *url) { (void)url; return 0; }
static void nui_plat_win_update_meta(NuiWindow *win) { (void)win; }
static void nui_plat_win_request_redraw(NuiWindow *win) { (void)win; }
static void nui_plat_win_ensure_anim(NuiWindow *win) { (void)win; }
static void nui_plat_win_close(NuiWindow *win) { (void)win; }
static void nui_plat_win_sync_natives(NuiWindow *win) { (void)win; }
static void nui_plat_destroy_native(NuiWindow *win, NuiElem *el) { (void)win; (void)el; }
static void nui_plat_measure_text(NuiWindow *win, const char *text, double font_size, int weight, int mono, double letter_spacing, double line_height, double max_w, double *out_w, double *out_h) {
    (void)win; (void)text; (void)font_size; (void)weight; (void)mono; (void)letter_spacing; (void)line_height; (void)max_w;
    if (out_w) *out_w = 0;
    if (out_h) *out_h = 0;
}
static void nui_plat_webview_cmd(NuiWindow *win, NuiElem *el, int cmd, const char *a, const char *b) { (void)win; (void)el; (void)cmd; (void)a; (void)b; }
static char *nui_plat_file_dialog(NuiWindow *win, int save_mode, const char *title, const char *arg) { (void)win; (void)save_mode; (void)title; (void)arg; return nui_strdup(""); }
static int nui_plat_win_screenshot(NuiWindow *win, const char *path) { (void)win; (void)path; return 0; }
static void nui_plat_schedule_timer(NuiApp *app, NuiTimer *t) { (void)app; (void)t; }
static void nui_plat_cancel_timer(NuiApp *app, NuiTimer *t) { (void)app; (void)t; }
#endif

/* ---------- Zero-Parsing Order-Independent Style Resolver ---------- */

static NuiKind nui_kind_from_tag(const char *tag) {
    if (!tag) return NUI_KIND_BOX;
    if (strcmp(tag, "#text") == 0 || strcmp(tag, "Text") == 0 || strcmp(tag, "Label") == 0 ||
        strcmp(tag, "H1") == 0 || strcmp(tag, "H2") == 0 || strcmp(tag, "H3") == 0 ||
        strcmp(tag, "P") == 0 || strcmp(tag, "Span") == 0 || strcmp(tag, "Code") == 0)
        return NUI_KIND_TEXT;
    if (strcmp(tag, "Button") == 0) return NUI_KIND_BUTTON;
    if (strcmp(tag, "Link") == 0 || strcmp(tag, "A") == 0) return NUI_KIND_LINK;
    if (strcmp(tag, "ScrollView") == 0) return NUI_KIND_SCROLL;
    if (strcmp(tag, "Input") == 0 || strcmp(tag, "TextField") == 0 || strcmp(tag, "PasswordInput") == 0)
        return NUI_KIND_INPUT;
    if (strcmp(tag, "TextArea") == 0) return NUI_KIND_TEXTAREA;
    if (strcmp(tag, "Checkbox") == 0) return NUI_KIND_CHECKBOX;
    if (strcmp(tag, "Switch") == 0 || strcmp(tag, "Toggle") == 0) return NUI_KIND_SWITCH;
    if (strcmp(tag, "Slider") == 0) return NUI_KIND_SLIDER;
    if (strcmp(tag, "Progress") == 0) return NUI_KIND_PROGRESS;
    if (strcmp(tag, "Image") == 0) return NUI_KIND_IMAGE;
    if (strcmp(tag, "Canvas") == 0) return NUI_KIND_CANVAS;
    if (strcmp(tag, "WebView") == 0) return NUI_KIND_WEBVIEW;
    if (strcmp(tag, "Divider") == 0 || strcmp(tag, "Separator") == 0) return NUI_KIND_DIVIDER;
    return NUI_KIND_BOX;
}

static void nui_style_init_defaults(NuiStyle *st, const char *tag, NuiKind kind, int is_dark, const NuiStyle *parent_st) {
    memset(st, 0, sizeof(*st));
    st->display = NUI_DISPLAY_FLEX;
    st->dir = NUI_DIR_COL;
    st->align_items = NUI_ALIGN_STRETCH;
    st->align_self = NUI_ALIGN_AUTO;
    st->flex_shrink = 1.0;
    st->opacity = 1.0;
    st->scale = 1.0;
    st->line_height = 0.0;
    st->letter_spacing = 0.0;
    st->spring_stiffness = 280.0;
    st->spring_damping = 24.0;
    st->grad_angle = 135.0;

    /* Inherit typography from parent */
    if (parent_st) {
        st->color = parent_st->color;
        st->font_size = parent_st->font_size;
        st->font_weight = parent_st->font_weight;
        st->font_mono = parent_st->font_mono;
        st->text_align = parent_st->text_align;
    } else {
        st->color = is_dark ? nui_hex_u32(0xf4f4f5, 1.0f) : nui_hex_u32(0x18181b, 1.0f);
        st->font_size = 14.0;
        st->font_weight = 400;
        st->font_mono = 0;
        st->text_align = NUI_TEXT_LEFT;
    }

    if (tag && strcmp(tag, "HStack") == 0) {
        st->dir = NUI_DIR_ROW;
    } else if (tag && strcmp(tag, "ZStack") == 0) {
        st->dir = NUI_DIR_STACK;
    } else if (tag && strcmp(tag, "Grid") == 0) {
        st->display = NUI_DISPLAY_GRID;
        st->grid_cols = 2;
    } else if (tag && strcmp(tag, "Spacer") == 0) {
        st->flex_grow = 1.0;
    } else if (tag && strcmp(tag, "H1") == 0) {
        st->font_size = 28.0; st->font_weight = 700;
    } else if (tag && strcmp(tag, "H2") == 0) {
        st->font_size = 22.0; st->font_weight = 700;
    } else if (tag && strcmp(tag, "H3") == 0) {
        st->font_size = 18.0; st->font_weight = 600;
    } else if (tag && strcmp(tag, "Code") == 0) {
        st->font_mono = 1;
    } else if (tag && (strcmp(tag, "Badge") == 0 || strcmp(tag, "Pill") == 0)) {
        st->dir = NUI_DIR_ROW;
        st->align_items = NUI_ALIGN_CENTER;
        st->justify = NUI_JUSTIFY_CENTER;
        st->pad[0] = st->pad[2] = 3.0;
        st->pad[1] = st->pad[3] = 8.0;
        st->radius_full = 1;
        st->font_size = 12.0;
        st->font_weight = 600;
        st->align_self = NUI_ALIGN_START;
    } else if (tag && strcmp(tag, "Card") == 0) {
        st->bg = is_dark ? nui_hex_u32(0x18181b, 1.0f) : nui_hex_u32(0xffffff, 1.0f);
        st->border_color = is_dark ? nui_hex_u32(0x27272a, 1.0f) : nui_hex_u32(0xe4e4e7, 1.0f);
        st->border_w[0] = st->border_w[1] = st->border_w[2] = st->border_w[3] = 1.0;
        st->radius = 12.0;
        st->pad[0] = st->pad[1] = st->pad[2] = st->pad[3] = 16.0;
    }

    if (kind == NUI_KIND_BUTTON) {
        st->dir = NUI_DIR_ROW;
        st->justify = NUI_JUSTIFY_CENTER;
        st->align_items = NUI_ALIGN_CENTER;
        st->cursor_pointer = 1;
        st->pad[0] = st->pad[2] = 8.0;
        st->pad[1] = st->pad[3] = 14.0;
        st->radius = 8.0;
        st->font_weight = 500;
        st->transition_ms = 120.0;
        st->flex_shrink = 0.0;
    } else if (kind == NUI_KIND_LINK) {
        st->dir = NUI_DIR_ROW;
        st->justify = NUI_JUSTIFY_START;
        st->align_items = NUI_ALIGN_CENTER;
        st->cursor_pointer = 1;
        st->transition_ms = 120.0;
        st->flex_shrink = 0.0;
    } else if (kind == NUI_KIND_SCROLL) {
        st->overflow_y = NUI_OVERFLOW_SCROLL;
        st->flex_grow = 1.0;
        st->min_h.kind = NUI_DIM_PX;
        st->min_h.val = 0.0;
    } else if (kind == NUI_KIND_INPUT) {
        st->h.kind = NUI_DIM_PX; st->h.val = 38.0;
        st->min_w.kind = NUI_DIM_PX; st->min_w.val = 120.0;
        st->pad[0] = st->pad[2] = 6.0;
        st->pad[1] = st->pad[3] = 10.0;
        st->radius = 8.0;
        st->bg = is_dark ? nui_hex_u32(0x18181b, 1.0f) : nui_hex_u32(0xffffff, 1.0f);
        st->border_color = is_dark ? nui_hex_u32(0x3f3f46, 1.0f) : nui_hex_u32(0xd4d4d8, 1.0f);
        st->border_w[0] = st->border_w[1] = st->border_w[2] = st->border_w[3] = 1.0;
        st->transition_ms = 120.0;
        st->flex_shrink = 0.0;
    } else if (kind == NUI_KIND_TEXTAREA) {
        st->h.kind = NUI_DIM_PX; st->h.val = 110.0;
        st->min_w.kind = NUI_DIM_PX; st->min_w.val = 160.0;
        st->pad[0] = st->pad[1] = st->pad[2] = st->pad[3] = 8.0;
        st->radius = 8.0;
        st->bg = is_dark ? nui_hex_u32(0x18181b, 1.0f) : nui_hex_u32(0xffffff, 1.0f);
        st->border_color = is_dark ? nui_hex_u32(0x3f3f46, 1.0f) : nui_hex_u32(0xd4d4d8, 1.0f);
        st->border_w[0] = st->border_w[1] = st->border_w[2] = st->border_w[3] = 1.0;
        st->flex_shrink = 0.0;
    } else if (kind == NUI_KIND_SWITCH) {
        st->w.kind = NUI_DIM_PX; st->w.val = 44.0;
        st->h.kind = NUI_DIM_PX; st->h.val = 24.0;
        st->radius_full = 1;
        st->cursor_pointer = 1;
        st->transition_ms = 160.0;
        st->use_spring = 1;
        st->flex_shrink = 0.0;
    } else if (kind == NUI_KIND_CHECKBOX) {
        st->w.kind = NUI_DIM_PX; st->w.val = 20.0;
        st->h.kind = NUI_DIM_PX; st->h.val = 20.0;
        st->radius = 5.0;
        st->cursor_pointer = 1;
        st->transition_ms = 120.0;
        st->flex_shrink = 0.0;
    } else if (kind == NUI_KIND_SLIDER) {
        st->h.kind = NUI_DIM_PX; st->h.val = 24.0;
        st->min_w.kind = NUI_DIM_PX; st->min_w.val = 120.0;
        st->cursor_pointer = 1;
        st->flex_shrink = 0.0;
    } else if (kind == NUI_KIND_PROGRESS) {
        st->h.kind = NUI_DIM_PX; st->h.val = 8.0;
        st->min_w.kind = NUI_DIM_PX; st->min_w.val = 80.0;
        st->radius_full = 1;
        st->bg = is_dark ? nui_hex_u32(0x27272a, 1.0f) : nui_hex_u32(0xe4e4e7, 1.0f);
        st->transition_ms = 180.0;
        st->flex_shrink = 0.0;
    } else if (kind == NUI_KIND_DIVIDER) {
        st->h.kind = NUI_DIM_PX; st->h.val = 1.0;
        st->bg = is_dark ? nui_hex_u32(0x27272a, 1.0f) : nui_hex_u32(0xe4e4e7, 1.0f);
        st->flex_shrink = 0.0;
    } else if (kind == NUI_KIND_WEBVIEW) {
        st->min_h.kind = NUI_DIM_PX; st->min_h.val = 160.0;
        st->overflow_x = NUI_OVERFLOW_HIDDEN;
        st->overflow_y = NUI_OVERFLOW_HIDDEN;
    } else if (kind == NUI_KIND_CANVAS) {
        st->min_h.kind = NUI_DIM_PX; st->min_h.val = 64.0;
        st->overflow_x = NUI_OVERFLOW_HIDDEN;
        st->overflow_y = NUI_OVERFLOW_HIDDEN;
    }
}

static void nui_style_apply_base(NuiStyle *st, const NuiStyleBase *src, int is_dark) {
    if (!st || !src || src->mask == 0) return;
    uint64_t m = src->mask;

    if (m & NUI_SM(NUI_SB_HIDDEN)) {
        if (src->hidden) st->display = NUI_DISPLAY_NONE;
        else if (st->display == NUI_DISPLAY_NONE) st->display = (st->grid_cols > 0) ? NUI_DISPLAY_GRID : NUI_DISPLAY_FLEX;
    }
    if (m & NUI_SM(NUI_SB_DIR))          st->dir = src->dir;
    if (m & NUI_SM(NUI_SB_WRAP))         st->wrap = src->wrap;
    if (m & NUI_SM(NUI_SB_JUSTIFY))      st->justify = src->justify;
    if (m & NUI_SM(NUI_SB_ALIGN_ITEMS))  st->align_items = src->align_items;
    if (m & NUI_SM(NUI_SB_ALIGN_SELF))   st->align_self = src->align_self;
    if (m & NUI_SM(NUI_SB_POSITION))     st->position = src->position;
    if (m & NUI_SM(NUI_SB_TOP))          { st->has_top = 1; st->top = src->top; }
    if (m & NUI_SM(NUI_SB_RIGHT))        { st->has_right = 1; st->right = src->right; }
    if (m & NUI_SM(NUI_SB_BOTTOM))       { st->has_bottom = 1; st->bottom = src->bottom; }
    if (m & NUI_SM(NUI_SB_LEFT))         { st->has_left = 1; st->left = src->left; }
    if (m & NUI_SM(NUI_SB_Z_INDEX))      st->z_index = src->z_index;
    if (m & NUI_SM(NUI_SB_OVERFLOW)) {
        if (src->overflow_mode == 1) {
            st->overflow_x = NUI_OVERFLOW_HIDDEN;
            st->overflow_y = NUI_OVERFLOW_HIDDEN;
        } else if (src->overflow_mode == 2) {
            st->overflow_x = NUI_OVERFLOW_HIDDEN;
            st->overflow_y = NUI_OVERFLOW_SCROLL;
        } else if (src->overflow_mode == 3) {
            st->overflow_x = NUI_OVERFLOW_SCROLL;
            st->overflow_y = NUI_OVERFLOW_VISIBLE;
        } else {
            st->overflow_x = NUI_OVERFLOW_VISIBLE;
            st->overflow_y = NUI_OVERFLOW_VISIBLE;
        }
    }
    if (m & NUI_SM(NUI_SB_CURSOR_PTR))   st->cursor_pointer = src->cursor_pointer;
    if (m & NUI_SM(NUI_SB_POINTER_NONE)) st->pointer_none = src->pointer_none;
    if (m & NUI_SM(NUI_SB_FLEX_GROW))    st->flex_grow = src->flex_grow;
    if (m & NUI_SM(NUI_SB_FLEX_SHRINK))  st->flex_shrink = src->flex_shrink;
    if (m & NUI_SM(NUI_SB_FLEX_BASIS))   { st->flex_basis.kind = src->flex_basis_kind; st->flex_basis.val = src->flex_basis_val; }
    if (m & NUI_SM(NUI_SB_W))            { st->w.kind = src->w_kind; st->w.val = src->w_val; }
    if (m & NUI_SM(NUI_SB_H))            { st->h.kind = src->h_kind; st->h.val = src->h_val; }
    if (m & NUI_SM(NUI_SB_MIN_W))        { st->min_w.kind = src->min_w_kind; st->min_w.val = src->min_w_val; }
    if (m & NUI_SM(NUI_SB_MAX_W))        { st->max_w.kind = src->max_w_kind; st->max_w.val = src->max_w_val; }
    if (m & NUI_SM(NUI_SB_MIN_H))        { st->min_h.kind = src->min_h_kind; st->min_h.val = src->min_h_val; }
    if (m & NUI_SM(NUI_SB_MAX_H))        { st->max_h.kind = src->max_h_kind; st->max_h.val = src->max_h_val; }
    if (m & NUI_SM(NUI_SB_PT))           st->pad[0] = src->pad[0];
    if (m & NUI_SM(NUI_SB_PR))           st->pad[1] = src->pad[1];
    if (m & NUI_SM(NUI_SB_PB))           st->pad[2] = src->pad[2];
    if (m & NUI_SM(NUI_SB_PL))           st->pad[3] = src->pad[3];
    if (m & NUI_SM(NUI_SB_MT))           st->margin[0] = src->margin[0];
    if (m & NUI_SM(NUI_SB_MR))           st->margin[1] = src->margin[1];
    if (m & NUI_SM(NUI_SB_MB))           st->margin[2] = src->margin[2];
    if (m & NUI_SM(NUI_SB_ML))           st->margin[3] = src->margin[3];
    if (m & NUI_SM(NUI_SB_GAP_X))        st->gap_x = src->gap_x;
    if (m & NUI_SM(NUI_SB_GAP_Y))        st->gap_y = src->gap_y;
    if (m & NUI_SM(NUI_SB_BG)) {
        NuiColor c = nui_color_unpack(src->bg);
        if (c.set) { st->bg = c; st->has_grad = 0; }
    }
    if (m & NUI_SM(NUI_SB_GRAD)) {
        NuiColor c1 = nui_color_unpack(src->grad_from);
        NuiColor c2 = nui_color_unpack(src->grad_to);
        if (c1.set && c2.set) {
            st->grad_angle = src->grad_angle;
            st->grad_from = c1;
            st->grad_to = c2;
            st->has_grad = 1;
        }
    }
    if (m & NUI_SM(NUI_SB_COLOR)) {
        NuiColor c = nui_color_unpack(src->color);
        if (c.set) st->color = c;
    }
    if (m & NUI_SM(NUI_SB_RADIUS)) {
        st->radius = src->radius;
        st->radius_full = src->radius_full;
    }
    if (m & NUI_SM(NUI_SB_BORDER_T))     st->border_w[0] = src->border_w[0];
    if (m & NUI_SM(NUI_SB_BORDER_R))     st->border_w[1] = src->border_w[1];
    if (m & NUI_SM(NUI_SB_BORDER_B))     st->border_w[2] = src->border_w[2];
    if (m & NUI_SM(NUI_SB_BORDER_L))     st->border_w[3] = src->border_w[3];
    if (m & NUI_SM(NUI_SB_BORDER_COLOR)) {
        NuiColor c = nui_color_unpack(src->border_color);
        if (c.set) st->border_color = c;
    }
    if (m & NUI_SM(NUI_SB_SHADOW)) {
        if (src->shadow_mode == 0) {
            st->has_shadow = 0;
        } else if (src->shadow_mode == 1) {
            st->has_shadow = 1; st->shadow_x = 0; st->shadow_y = 1; st->shadow_blur = 3; st->shadow_spread = 0;
            st->shadow_color = nui_rgba_f(0, 0, 0, is_dark ? 0.40f : 0.12f);
        } else if (src->shadow_mode == 2) {
            st->has_shadow = 1; st->shadow_x = 0; st->shadow_y = 4; st->shadow_blur = 10; st->shadow_spread = 0;
            st->shadow_color = nui_rgba_f(0, 0, 0, is_dark ? 0.50f : 0.16f);
        } else if (src->shadow_mode == 3) {
            st->has_shadow = 1; st->shadow_x = 0; st->shadow_y = 10; st->shadow_blur = 22; st->shadow_spread = 0;
            st->shadow_color = nui_rgba_f(0, 0, 0, is_dark ? 0.58f : 0.20f);
        } else if (src->shadow_mode == 4) {
            NuiColor c = nui_color_unpack(src->shadow_color);
            st->has_shadow = 1;
            st->shadow_x = src->shadow_x;
            st->shadow_y = src->shadow_y;
            st->shadow_blur = src->shadow_blur;
            st->shadow_spread = 0;
            st->shadow_color = c.set ? c : nui_rgba_f(0, 0, 0, is_dark ? 0.50f : 0.16f);
        }
    }
    if (m & NUI_SM(NUI_SB_FONT_SIZE))      { st->font_size = src->font_size; st->font_size_set = 1; }
    if (m & NUI_SM(NUI_SB_FONT_WEIGHT))    { st->font_weight = src->font_weight; st->font_weight_set = 1; }
    if (m & NUI_SM(NUI_SB_FONT_MONO))      { st->font_mono = src->font_mono; st->font_mono_set = 1; }
    if (m & NUI_SM(NUI_SB_LETTER_SPACING)) { st->letter_spacing = src->letter_spacing; st->letter_spacing_set = 1; }
    if (m & NUI_SM(NUI_SB_LINE_HEIGHT))    { st->line_height = src->line_height; st->line_height_set = 1; }
    if (m & NUI_SM(NUI_SB_TEXT_ALIGN))  { st->text_align = src->text_align; st->text_align_set = 1; }
    if (m & NUI_SM(NUI_SB_TRUNCATE))    st->truncate = src->truncate;
    if (m & NUI_SM(NUI_SB_OPACITY))     st->opacity = nui_clampd(src->opacity, 0.0, 1.0);
    if (m & NUI_SM(NUI_SB_SCALE))       st->scale = src->scale;
    if (m & NUI_SM(NUI_SB_TRANSLATE))   { st->translate_x = src->translate_x; st->translate_y = src->translate_y; }
    if (m & NUI_SM(NUI_SB_ROTATE))      st->rotate_deg = src->rotate_deg;
    if (m & NUI_SM(NUI_SB_TRANSITION))  st->transition_ms = src->transition_ms;
    if (m & NUI_SM(NUI_SB_SPRING)) {
        st->use_spring = src->use_spring;
        st->spring_stiffness = src->spring_stiffness;
        st->spring_damping = src->spring_damping;
    }
    if (m & NUI_SM(NUI_SB_FS_CLAMP))     { st->fs_clamp = src->fs_clamp; st->fs_clamp.set = 1; }
    if (m & NUI_SM(NUI_SB_PX_CLAMP))     { st->px_clamp = src->px_clamp; st->px_clamp.set = 1; }
    if (m & NUI_SM(NUI_SB_PT_CLAMP))     { st->pt_clamp = src->pt_clamp; st->pt_clamp.set = 1; }
    if (m & NUI_SM(NUI_SB_PB_CLAMP))     { st->pb_clamp = src->pb_clamp; st->pb_clamp.set = 1; }
    if (m & NUI_SM(NUI_SB_GAP_CLAMP))    { st->gap_clamp = src->gap_clamp; st->gap_clamp.set = 1; }
    if (m & NUI_SM(NUI_SB_ML_EM))        { st->ml_em = src->ml_em; st->ml_em_set = 1; }
    if (m & NUI_SM(NUI_SB_STICKY))       { st->sticky_top = src->sticky_top; st->sticky_set = 1; }
}

static void nui_style_apply_spec(NuiStyle *st, const NuiStyleSpec *spec, int is_dark, int is_hovered, int is_pressed, int is_focused) {
    if (!st || !spec) return;
    nui_style_apply_base(st, &spec->base, is_dark);
    if (is_dark && spec->states[NUI_ST_DARK])  nui_style_apply_base(st, spec->states[NUI_ST_DARK], is_dark);
    if (!is_dark && spec->states[NUI_ST_LIGHT]) nui_style_apply_base(st, spec->states[NUI_ST_LIGHT], is_dark);
    if (is_hovered) {
        if (spec->states[NUI_ST_HOVER]) nui_style_apply_base(st, spec->states[NUI_ST_HOVER], is_dark);
        if (is_dark && spec->states[NUI_ST_DARK_HOVER]) nui_style_apply_base(st, spec->states[NUI_ST_DARK_HOVER], is_dark);
        if (!is_dark && spec->states[NUI_ST_LIGHT_HOVER]) nui_style_apply_base(st, spec->states[NUI_ST_LIGHT_HOVER], is_dark);
    }
    if (is_pressed) {
        if (spec->states[NUI_ST_ACTIVE]) nui_style_apply_base(st, spec->states[NUI_ST_ACTIVE], is_dark);
        if (is_dark && spec->states[NUI_ST_DARK_ACTIVE]) nui_style_apply_base(st, spec->states[NUI_ST_DARK_ACTIVE], is_dark);
        if (!is_dark && spec->states[NUI_ST_LIGHT_ACTIVE]) nui_style_apply_base(st, spec->states[NUI_ST_LIGHT_ACTIVE], is_dark);
    }
    if (is_focused) {
        if (spec->states[NUI_ST_FOCUS]) nui_style_apply_base(st, spec->states[NUI_ST_FOCUS], is_dark);
        if (is_dark && spec->states[NUI_ST_DARK_FOCUS]) nui_style_apply_base(st, spec->states[NUI_ST_DARK_FOCUS], is_dark);
        if (!is_dark && spec->states[NUI_ST_LIGHT_FOCUS]) nui_style_apply_base(st, spec->states[NUI_ST_LIGHT_FOCUS], is_dark);
    }
}

/* Container-only layout ergonomics (`VStack(gap: 12)`, `Grid(cols: 3, gap: 14)`) */
static void nui_apply_container_props(NuiStyle *st, GraceUiNode *node) {
    if (!st || !node) return;
    for (int64_t i = 0; i < node->prop_len; i++) {
        const char *k = node->props[i].key;
        const char *v = node->props[i].val;
        if (!k || !v) continue;
        if (strcmp(k, "gap") == 0) {
            st->gap_x = st->gap_y = strtod(v, NULL);
        } else if (strcmp(k, "gap_x") == 0) {
            st->gap_x = strtod(v, NULL);
        } else if (strcmp(k, "gap_y") == 0) {
            st->gap_y = strtod(v, NULL);
        } else if (strcmp(k, "cols") == 0) {
            int c = atoi(v);
            if (c >= 1) {
                st->display = NUI_DISPLAY_GRID;
                st->grid_cols = c;
            }
        }
    }
}

/* Generational frame-arena tracking for transient `Style` values built inside `render()` */
static void nui_track_frame_style(NuiStyleSpec *spec) {
    NuiWindow *win = g_nui_tracking_win;
    if (!win || !spec) return;
    if (win->frame_style_len >= win->frame_style_cap) {
        win->frame_style_cap = win->frame_style_cap ? win->frame_style_cap * 2 : 64;
        win->frame_styles = (NuiStyleSpec **)realloc(
            win->frame_styles, (size_t)win->frame_style_cap * sizeof(NuiStyleSpec *)
        );
    }
    win->frame_styles[win->frame_style_len++] = spec;
}

static void nui_win_sweep_frame_styles(NuiWindow *win, int keep_len) {
    if (!win) return;
    for (int i = keep_len; i < win->frame_style_len; i++) {
        nui_style_spec_destroy(win->frame_styles[i]);
        free(win->frame_styles[i]);
    }
    win->frame_style_len = keep_len;
}

/* ---------- Retained Element Lifecycle & Reconciler ---------- */

static const char *nui_node_prop_ref(GraceUiNode *n, const char *key) {
    if (!n || !key) return NULL;
    for (int64_t i = 0; i < n->prop_len; i++) {
        if (strcmp(n->props[i].key, key) == 0) return n->props[i].val;
    }
    return NULL;
}

static void nui_elem_destroy(NuiWindow *win, NuiElem *el) {
    if (!el) return;
    if (win) {
        if (win->hovered_el == el) win->hovered_el = NULL;
        if (win->pressed_el == el) win->pressed_el = NULL;
        if (win->focused_el == el) win->focused_el = NULL;
        if (win->dragging_slider == el) win->dragging_slider = NULL;
    }
    for (int i = 0; i < el->child_len; i++) {
        nui_elem_destroy(win, el->children[i]);
    }
    free(el->children);
    if (el->native_widget) {
        nui_plat_destroy_native(win, el);
        el->native_widget = NULL;
        el->native_aux = NULL;
    }
    nui_canvas_destroy(&el->canvas);
    nui_style_spec_destroy(&el->style_spec);
    if (el->source) grace_ui_free(el->source);
    free(el->tag);
    free(el->id);
    free(el->key);
    free(el->text);
    free(el->value);
    free(el->placeholder);
    free(el->url);
    free(el->html);
    free(el->src);
    free(el->aria_label);
    free(el->href);
    free(el->target);
    free(el->last_loaded_url);
    free(el->last_loaded_html);
    free(el);
}

static NuiElem *nui_elem_new(void) {
    NuiElem *el = (NuiElem *)calloc(1, sizeof(NuiElem));
    el->uid = g_nui_next_uid++;
    el->slider_max = 100.0;
    return el;
}

static void nui_set_str(char **dst, const char *val) {
    const char *v = val ? val : "";
    if (*dst && strcmp(*dst, v) == 0) return;
    free(*dst);
    *dst = nui_strdup(v);
}

static void nui_sync_anim_targets(NuiElem *el) {
    const NuiStyle *st = &el->style;
    double dur = st->transition_ms;
    int spr = st->use_spring;
    double k = st->spring_stiffness, d = st->spring_damping;

    NuiColor bg = st->bg;
    if (!bg.set) bg = nui_rgba_f(0, 0, 0, 0);
    nui_anim_set_target(&el->a_bg_r, bg.r, dur, spr, k, d);
    nui_anim_set_target(&el->a_bg_g, bg.g, dur, spr, k, d);
    nui_anim_set_target(&el->a_bg_b, bg.b, dur, spr, k, d);
    nui_anim_set_target(&el->a_bg_a, bg.a, dur, spr, k, d);

    NuiColor bd = st->border_color;
    if (!bd.set) bd = nui_rgba_f(0, 0, 0, 0);
    nui_anim_set_target(&el->a_bd_r, bd.r, dur, spr, k, d);
    nui_anim_set_target(&el->a_bd_g, bd.g, dur, spr, k, d);
    nui_anim_set_target(&el->a_bd_b, bd.b, dur, spr, k, d);
    nui_anim_set_target(&el->a_bd_a, bd.a, dur, spr, k, d);

    NuiColor fg = st->color;
    if (!fg.set) fg = nui_rgba_f(1, 1, 1, 1);
    nui_anim_set_target(&el->a_fg_r, fg.r, dur, spr, k, d);
    nui_anim_set_target(&el->a_fg_g, fg.g, dur, spr, k, d);
    nui_anim_set_target(&el->a_fg_b, fg.b, dur, spr, k, d);
    nui_anim_set_target(&el->a_fg_a, fg.a, dur, spr, k, d);

    nui_anim_set_target(&el->a_opacity, st->opacity, dur, spr, k, d);
    nui_anim_set_target(&el->a_scale, st->scale, dur, spr, k, d);
    nui_anim_set_target(&el->a_tx, st->translate_x, dur, spr, k, d);
    nui_anim_set_target(&el->a_ty, st->translate_y, dur, spr, k, d);
    nui_anim_set_target(&el->a_rot, st->rotate_deg, dur, spr, k, d);
    nui_anim_set_target(&el->a_radius, st->radius, dur, spr, k, d);

    double thumb_target = 0.0;
    if (el->kind == NUI_KIND_SWITCH || el->kind == NUI_KIND_CHECKBOX) {
        thumb_target = el->checked ? 1.0 : 0.0;
    } else if (el->kind == NUI_KIND_PROGRESS) {
        thumb_target = nui_clampd(el->progress_val, 0.0, 1.0);
    } else if (el->kind == NUI_KIND_SLIDER) {
        double span = el->slider_max - el->slider_min;
        thumb_target = span > 1e-9 ? nui_clampd((el->slider_val - el->slider_min) / span, 0.0, 1.0) : 0.0;
    }
    nui_anim_set_target(&el->a_thumb, thumb_target, dur > 0.0 ? dur : 160.0, spr, k, d);
}

static int nui_win_effective_dark(NuiWindow *win) {
    if (!win) return 1;
    if (win->theme_override == 1) return 1;
    if (win->theme_override == 2) return 0;
    if (win->app) {
        if (win->app->theme_override == 1) return 1;
        if (win->app->theme_override == 2) return 0;
        return nui_plat_is_dark(win->app);
    }
    return 1;
}

static void nui_resolve_elem_style(NuiWindow *win, NuiElem *el, const NuiStyle *parent_st) {
    int is_dark = nui_win_effective_dark(win);
    nui_style_init_defaults(&el->style, el->tag, el->kind, is_dark, parent_st);
    if (el->has_style_spec) {
        nui_style_apply_spec(&el->style, &el->style_spec, is_dark, el->hovered, el->pressed, el->focused);
    }
    nui_apply_container_props(&el->style, el->source);
    double vw = (win && win->width > 0) ? (double)win->width : 1440.0;
    if (el->style.fs_clamp.set) {
        el->style.font_size = nui_clampd(vw * (double)el->style.fs_clamp.vw * 0.01, (double)el->style.fs_clamp.lo, (double)el->style.fs_clamp.hi);
        el->style.font_size_set = 1;
    }
    if (el->style.px_clamp.set) {
        double v = nui_clampd(vw * (double)el->style.px_clamp.vw * 0.01, (double)el->style.px_clamp.lo, (double)el->style.px_clamp.hi);
        el->style.pad[1] = v; el->style.pad[3] = v;
    }
    if (el->style.pt_clamp.set) {
        el->style.pad[0] = nui_clampd(vw * (double)el->style.pt_clamp.vw * 0.01, (double)el->style.pt_clamp.lo, (double)el->style.pt_clamp.hi);
    }
    if (el->style.pb_clamp.set) {
        el->style.pad[2] = nui_clampd(vw * (double)el->style.pb_clamp.vw * 0.01, (double)el->style.pb_clamp.lo, (double)el->style.pb_clamp.hi);
    }
    if (el->style.gap_clamp.set) {
        double g = nui_clampd(vw * (double)el->style.gap_clamp.vw * 0.01, (double)el->style.gap_clamp.lo, (double)el->style.gap_clamp.hi);
        el->style.gap_x = g; el->style.gap_y = g;
    }
    if (el->style.ml_em_set) {
        el->style.margin[3] = el->style.ml_em * el->style.font_size;
    }
    if (el->disabled) el->style.opacity *= 0.5;
    nui_sync_anim_targets(el);
}

static void nui_resolve_tree_styles(NuiWindow *win, NuiElem *el, const NuiStyle *parent_st) {
    if (!el) return;
    nui_resolve_elem_style(win, el, parent_st);
    for (int i = 0; i < el->child_len; i++) {
        nui_resolve_tree_styles(win, el->children[i], &el->style);
    }
}

static int nui_can_reuse(NuiElem *old_el, GraceUiNode *node) {
    if (!old_el || !node) return 0;
    if (!nui_streq(old_el->tag, node->tag)) return 0;
    const char *nk = nui_node_prop_ref(node, "key");
    if (nk && nk[0]) return old_el->key && strcmp(old_el->key, nk) == 0;
    if (old_el->key && old_el->key[0]) return 0;
    if (node->id && node->id[0]) return old_el->id && strcmp(old_el->id, node->id) == 0;
    if (old_el->id && old_el->id[0]) return 0;
    return 1;
}

static NuiElem *nui_reconcile(NuiWindow *win, NuiElem *old_el, GraceUiNode *node, NuiElem *parent, const NuiStyle *parent_st) {
    if (!node) {
        if (old_el) nui_elem_destroy(win, old_el);
        return NULL;
    }

    NuiElem *el = NULL;
    if (nui_can_reuse(old_el, node)) {
        el = old_el;
    } else {
        if (old_el) nui_elem_destroy(win, old_el);
        el = nui_elem_new();
    }

    el->parent = parent;
    el->kind = nui_kind_from_tag(node->tag);
    nui_set_str(&el->tag, node->tag);
    nui_set_str(&el->id, node->id);
    nui_set_str(&el->key, nui_node_prop_ref(node, "key"));
    if (node->style) {
        nui_style_spec_copy_into(&el->style_spec, (const NuiStyleSpec *)node->style);
        el->has_style_spec = 1;
    } else {
        nui_style_spec_destroy(&el->style_spec);
        el->has_style_spec = 0;
    }
    nui_set_str(&el->aria_label, nui_node_prop_ref(node, "aria-label"));
    nui_set_str(&el->placeholder, nui_node_prop_ref(node, "placeholder"));
    nui_set_str(&el->src, nui_node_prop_ref(node, "src"));
    nui_set_str(&el->url, nui_node_prop_ref(node, "url"));
    nui_set_str(&el->html, nui_node_prop_ref(node, "html"));
    nui_set_str(&el->href, nui_node_prop_ref(node, "href"));
    nui_set_str(&el->target, nui_node_prop_ref(node, "target"));

    const char *ext_p = nui_node_prop_ref(node, "external");
    el->is_external = (ext_p && (strcmp(ext_p, "true") == 0 || strcmp(ext_p, "1") == 0)) ||
        (el->target && strcmp(el->target, "_blank") == 0) ||
        (el->href && (nui_starts_with(el->href, "http://") || nui_starts_with(el->href, "https://") ||
                      nui_starts_with(el->href, "mailto:") || nui_starts_with(el->href, "tel:"))) ? 1 : 0;

    const char *val_p = nui_node_prop_ref(node, "value");
    if (val_p) nui_set_str(&el->value, val_p);
    else if (!el->value) el->value = nui_strdup("");

    const char *dis_p = nui_node_prop_ref(node, "disabled");
    el->disabled = (dis_p && strcmp(dis_p, "true") == 0) ? 1 : 0;

    const char *chk_p = nui_node_prop_ref(node, "checked");
    if (chk_p) el->checked = (strcmp(chk_p, "true") == 0 || strcmp(chk_p, "1") == 0) ? 1 : 0;
    else if ((el->kind == NUI_KIND_SWITCH || el->kind == NUI_KIND_CHECKBOX) && nui_has_fn_prop(node, "on_toggle")) {
        el->checked = 0;
    }

    el->is_password = (strcmp(node->tag, "PasswordInput") == 0) ||
        (nui_node_prop_ref(node, "password") && strcmp(nui_node_prop_ref(node, "password"), "true") == 0);

    if (el->kind == NUI_KIND_SLIDER) {
        const char *pmin = nui_node_prop_ref(node, "min");
        const char *pmax = nui_node_prop_ref(node, "max");
        const char *pval = nui_node_prop_ref(node, "value");
        el->slider_min = pmin ? strtod(pmin, NULL) : 0.0;
        el->slider_max = pmax ? strtod(pmax, NULL) : 100.0;
        if (el->slider_max <= el->slider_min) el->slider_max = el->slider_min + 1.0;
        if (pval) el->slider_val = nui_clampd(strtod(pval, NULL), el->slider_min, el->slider_max);
    } else if (el->kind == NUI_KIND_PROGRESS) {
        const char *pval = nui_node_prop_ref(node, "value");
        const char *pmax = nui_node_prop_ref(node, "max");
        double v = pval ? strtod(pval, NULL) : 0.0;
        double m = pmax ? strtod(pmax, NULL) : (v > 1.0 ? 100.0 : 1.0);
        el->progress_val = m > 0.0 ? nui_clampd(v / m, 0.0, 1.0) : 0.0;
    }

    if (el->source != node) {
        if (el->source) grace_ui_free(el->source);
        el->source = grace_ui_retain(node);
    }

    /* Collapse text children on leaf text-bearing nodes (`Text`, `Button`, `Badge`, `#text`) */
    int has_elem_children = 0;
    for (int64_t i = 0; i < node->child_len; i++) {
        if (strcmp(node->children[i]->tag, "#text") != 0) { has_elem_children = 1; break; }
    }
    if (el->kind == NUI_KIND_TEXT || ((el->kind == NUI_KIND_BUTTON || el->kind == NUI_KIND_LINK) && !has_elem_children)) {
        char *txt = grace_ui_text(node);
        nui_set_str(&el->text, txt);
        free(txt);
    } else {
        nui_set_str(&el->text, node->text);
    }

    /* Resolve style & animation targets */
    nui_resolve_elem_style(win, el, parent_st);

    /* Reconcile children (for non-leaf elements) */
    int want_children = (!has_elem_children && (el->kind == NUI_KIND_TEXT || el->kind == NUI_KIND_BUTTON || el->kind == NUI_KIND_LINK)) ? 0 : (int)node->child_len;

    NuiElem **old_kids = el->children;
    int old_n = el->child_len;
    unsigned char *used = old_n > 0 ? (unsigned char *)calloc((size_t)old_n, 1) : NULL;

    NuiElem **new_kids = want_children > 0 ? (NuiElem **)calloc((size_t)want_children, sizeof(NuiElem *)) : NULL;
    for (int i = 0; i < want_children; i++) {
        GraceUiNode *cn = node->children[i];
        int match = -1;
        /* 1. Try exact key/id match first */
        const char *ckey = nui_node_prop_ref(cn, "key");
        const char *cid = cn->id;
        if ((ckey && ckey[0]) || (cid && cid[0])) {
            for (int j = 0; j < old_n; j++) {
                if (!used[j] && nui_can_reuse(old_kids[j], cn)) { match = j; break; }
            }
        }
        /* 2. Fall back to positional match */
        if (match < 0 && i < old_n && !used[i] && nui_can_reuse(old_kids[i], cn)) {
            match = i;
        }
        NuiElem *prev = NULL;
        if (match >= 0) {
            used[match] = 1;
            prev = old_kids[match];
        }
        new_kids[i] = nui_reconcile(win, prev, cn, el, &el->style);
    }

    for (int j = 0; j < old_n; j++) {
        if (!used[j]) nui_elem_destroy(win, old_kids[j]);
    }
    free(used);
    free(old_kids);
    el->children = new_kids;
    el->child_len = want_children;
    el->child_cap = want_children;
    return el;
}

/* ---------- Text Measurement (Platform Pango/CoreText + Headless Fallback) ---------- */

static void nui_measure_text_fallback(const char *text, double font_size, int weight, int mono, double letter_spacing, double line_height, double max_w, double *out_w, double *out_h) {
    double lh_mul = line_height > 0.0 ? line_height : (font_size >= 48.0 ? 1.04 : 1.35);
    if (!text || !text[0]) {
        if (out_w) *out_w = 0.0;
        if (out_h) *out_h = font_size * lh_mul;
        return;
    }
    double avg_cw = font_size * (mono ? 0.60 : (weight >= 600 ? 0.56 : 0.53));
    double ls_px = letter_spacing * font_size;
    double line_h = font_size * lh_mul;
    double cur_w = 0.0, max_line_w = 0.0;
    int lines = 1;
    const unsigned char *p = (const unsigned char *)text;
    while (*p) {
        if (*p == '\n') {
            if (cur_w > max_line_w) max_line_w = cur_w;
            cur_w = 0.0;
            lines++;
            p++;
            continue;
        }
        /* Advance one UTF-8 codepoint */
        double cw = avg_cw;
        if (*p < 0x80) {
            if (*p == 'i' || *p == 'l' || *p == 'I' || *p == '.' || *p == ',' || *p == ':') cw = mono ? avg_cw : avg_cw * 0.52;
            else if (*p == 'W' || *p == 'M' || *p == 'm' || *p == 'w') cw = mono ? avg_cw : avg_cw * 1.32;
            else if (*p == ' ') cw = avg_cw * 0.65;
            p++;
        } else if ((*p & 0xE0) == 0xC0) { p += 2; }
        else if ((*p & 0xF0) == 0xE0) { cw = font_size * 0.95; p += 3; } /* CJK/symbols */
        else if ((*p & 0xF8) == 0xF0) { cw = font_size * 1.05; p += 4; } /* Emoji */
        else { p++; }
        cw = nui_fmaxd(1.0, cw + ls_px);

        if (max_w > 0.0 && cur_w > 0.0 && cur_w + cw > max_w) {
            if (cur_w > max_line_w) max_line_w = cur_w;
            cur_w = cw;
            lines++;
        } else {
            cur_w += cw;
        }
    }
    if (cur_w > max_line_w) max_line_w = cur_w;
    if (out_w) *out_w = max_w > 0.0 ? nui_fmind(max_line_w, max_w) : max_line_w;
    if (out_h) *out_h = (double)lines * line_h;
}

static void nui_measure_text(NuiWindow *win, const char *text, double font_size, int weight, int mono, double letter_spacing, double line_height, double max_w, double *out_w, double *out_h) {
    double w = 0.0, h = 0.0;
    if (win && !win->headless) {
        nui_plat_measure_text(win, text, font_size, weight, mono, letter_spacing, line_height, max_w, &w, &h);
    }
    if (w <= 0.0 && h <= 0.0) {
        nui_measure_text_fallback(text, font_size, weight, mono, letter_spacing, line_height, max_w, &w, &h);
    }
    if (out_w) *out_w = w;
    if (out_h) *out_h = h;
}

/* ---------- Flexbox + CSS Grid + ZStack Layout Engine ---------- */

static double nui_resolve_dim(NuiDim d, double parent_size, double fallback) {
    if (d.kind == NUI_DIM_PX) return d.val;
    if (d.kind == NUI_DIM_PCT && parent_size >= 0.0) return parent_size * (d.val / 100.0);
    return fallback;
}

static double nui_clamp_size(double v, NuiDim mn, NuiDim mx, double parent_size) {
    if (mn.kind != NUI_DIM_AUTO) {
        double lo = nui_resolve_dim(mn, parent_size, 0.0);
        if (v < lo) v = lo;
    }
    if (mx.kind != NUI_DIM_AUTO) {
        double hi = nui_resolve_dim(mx, parent_size, 1e9);
        if (v > hi) v = hi;
    }
    return v < 0.0 ? 0.0 : v;
}

static void nui_measure_intrinsic(NuiWindow *win, NuiElem *el, double avail_w, double avail_h, double *out_w, double *out_h) {
    const NuiStyle *st = &el->style;
    if (st->display == NUI_DISPLAY_NONE) {
        *out_w = 0.0; *out_h = 0.0; return;
    }
    double pad_h = st->pad[1] + st->pad[3];
    double pad_v = st->pad[0] + st->pad[2];
    double bdr_h = st->border_w[1] + st->border_w[3];
    double bdr_v = st->border_w[0] + st->border_w[2];
    double explicit_w = nui_resolve_dim(st->w, avail_w, -1.0);
    double explicit_h = nui_resolve_dim(st->h, avail_h, -1.0);

    if (el->kind == NUI_KIND_TEXT) {
        double max_tw = -1.0;
        if (explicit_w >= 0.0) max_tw = nui_fmaxd(0.0, explicit_w - pad_h - bdr_h);
        else if (st->max_w.kind != NUI_DIM_AUTO) max_tw = nui_fmaxd(0.0, nui_resolve_dim(st->max_w, avail_w, avail_w) - pad_h - bdr_h);
        else if (avail_w > 0.0) max_tw = nui_fmaxd(0.0, avail_w - pad_h - bdr_h);
        double tw = 0.0, th = 0.0;
        nui_measure_text(win, el->text, st->font_size, st->font_weight, st->font_mono, st->letter_spacing, st->line_height, st->truncate ? -1.0 : max_tw, &tw, &th);
        el->text_w = tw;
        el->text_h = th;
        double w = explicit_w >= 0.0 ? explicit_w : (tw + pad_h + bdr_h);
        double h = explicit_h >= 0.0 ? explicit_h : (th + pad_v + bdr_v);
        *out_w = nui_clamp_size(w, st->min_w, st->max_w, avail_w);
        *out_h = nui_clamp_size(h, st->min_h, st->max_h, avail_h);
        return;
    }

    if ((el->kind == NUI_KIND_BUTTON || el->kind == NUI_KIND_LINK) && el->child_len == 0) {
        double tw = 0.0, th = 0.0;
        nui_measure_text(win, el->text, st->font_size, st->font_weight, st->font_mono, st->letter_spacing, st->line_height, -1.0, &tw, &th);
        el->text_w = tw;
        el->text_h = th;
        double w = explicit_w >= 0.0 ? explicit_w : (tw + pad_h + bdr_h);
        double h = explicit_h >= 0.0 ? explicit_h : (th + pad_v + bdr_v);
        *out_w = nui_clamp_size(w, st->min_w, st->max_w, avail_w);
        *out_h = nui_clamp_size(h, st->min_h, st->max_h, avail_h);
        return;
    }

    if (el->kind == NUI_KIND_INPUT || el->kind == NUI_KIND_TEXTAREA ||
        el->kind == NUI_KIND_SWITCH || el->kind == NUI_KIND_CHECKBOX ||
        el->kind == NUI_KIND_SLIDER || el->kind == NUI_KIND_PROGRESS ||
        el->kind == NUI_KIND_DIVIDER || el->kind == NUI_KIND_CANVAS ||
        el->kind == NUI_KIND_WEBVIEW || el->kind == NUI_KIND_IMAGE) {
        double w = explicit_w >= 0.0 ? explicit_w : (st->min_w.kind == NUI_DIM_PX ? st->min_w.val : 0.0);
        double h = explicit_h >= 0.0 ? explicit_h : (st->min_h.kind == NUI_DIM_PX ? st->min_h.val : 0.0);
        *out_w = nui_clamp_size(w, st->min_w, st->max_w, avail_w);
        *out_h = nui_clamp_size(h, st->min_h, st->max_h, avail_h);
        return;
    }

    /* Container intrinsic measurement (clamp width/height by min/max BEFORE measuring children!) */
    double eff_w = explicit_w >= 0.0
        ? nui_clamp_size(explicit_w, st->min_w, st->max_w, avail_w)
        : (avail_w >= 0.0 && st->max_w.kind != NUI_DIM_AUTO ? nui_fmind(avail_w, nui_resolve_dim(st->max_w, avail_w, avail_w)) : avail_w);
    double eff_h = explicit_h >= 0.0
        ? nui_clamp_size(explicit_h, st->min_h, st->max_h, avail_h)
        : avail_h;
    double inner_avail_w = eff_w >= 0.0 ? nui_fmaxd(0.0, eff_w - pad_h) : -1.0;
    double inner_avail_h = eff_h >= 0.0 ? nui_fmaxd(0.0, eff_h - pad_v) : -1.0;
    double cw = 0.0, ch = 0.0;

    if (st->display == NUI_DISPLAY_GRID) {
        int cols = st->grid_cols > 0 ? st->grid_cols : 1;
        double col_w = inner_avail_w > 0.0 ? nui_fmaxd(0.0, (inner_avail_w - st->gap_x * (cols - 1)) / (double)cols) : -1.0;
        int flow_idx = 0;
        double row_h = 0.0;
        for (int i = 0; i < el->child_len; i++) {
            NuiElem *c = el->children[i];
            if (c->style.display == NUI_DISPLAY_NONE || c->style.position == NUI_POS_ABSOLUTE) continue;
            double mw = 0, mh = 0;
            nui_measure_intrinsic(win, c, col_w, inner_avail_h, &mw, &mh);
            mw += c->style.margin[1] + c->style.margin[3];
            mh += c->style.margin[0] + c->style.margin[2];
            if (mh > row_h) row_h = mh;
            if ((flow_idx % cols) == cols - 1 || i == el->child_len - 1) {
                if (ch > 0.0) ch += st->gap_y;
                ch += row_h;
                row_h = 0.0;
            }
            flow_idx++;
        }
        cw = inner_avail_w > 0.0 ? inner_avail_w : 0.0;
    } else if (st->dir == NUI_DIR_ROW && inner_avail_w > 0.0 && !st->wrap) {
        /* 2-pass row intrinsic measurement: measure fixed items first so flex_grow items wrap to their real column width */
        int flow_count = 0;
        double fixed_w = 0.0, total_grow = 0.0;
        for (int i = 0; i < el->child_len; i++) {
            NuiElem *c = el->children[i];
            if (c->style.display == NUI_DISPLAY_NONE || c->style.position == NUI_POS_ABSOLUTE) continue;
            flow_count++;
            if (c->style.flex_grow > 0.0 && c->style.w.kind == NUI_DIM_AUTO) {
                total_grow += c->style.flex_grow;
                fixed_w += c->style.margin[1] + c->style.margin[3];
            } else {
                double mw = 0, mh = 0;
                nui_measure_intrinsic(win, c, inner_avail_w, inner_avail_h, &mw, &mh);
                mw += c->style.margin[1] + c->style.margin[3];
                mh += c->style.margin[0] + c->style.margin[2];
                fixed_w += mw;
                if (mh > ch) ch = mh;
            }
        }
        double total_gaps = flow_count > 1 ? st->gap_x * (double)(flow_count - 1) : 0.0;
        double rem_w = nui_fmaxd(0.0, inner_avail_w - fixed_w - total_gaps);
        cw = fixed_w + total_gaps;
        if (total_grow > 0.0) {
            for (int i = 0; i < el->child_len; i++) {
                NuiElem *c = el->children[i];
                if (c->style.display == NUI_DISPLAY_NONE || c->style.position == NUI_POS_ABSOLUTE) continue;
                if (c->style.flex_grow > 0.0 && c->style.w.kind == NUI_DIM_AUTO) {
                    double share_w = rem_w * (c->style.flex_grow / total_grow);
                    share_w = nui_clamp_size(share_w, c->style.min_w, c->style.max_w, inner_avail_w);
                    double mw = 0, mh = 0;
                    nui_measure_intrinsic(win, c, share_w, inner_avail_h, &mw, &mh);
                    mh += c->style.margin[0] + c->style.margin[2];
                    if (mh > ch) ch = mh;
                    cw += share_w;
                }
            }
        }
    } else if (st->dir == NUI_DIR_ROW && st->wrap && inner_avail_w > 0.0) {
        double cur_x = 0.0, cur_row_h = 0.0, max_row_w = 0.0;
        int row_items = 0;
        for (int i = 0; i < el->child_len; i++) {
            NuiElem *c = el->children[i];
            if (c->style.display == NUI_DISPLAY_NONE || c->style.position == NUI_POS_ABSOLUTE) continue;
            double mw = 0, mh = 0;
            nui_measure_intrinsic(win, c, inner_avail_w, inner_avail_h, &mw, &mh);
            mw += c->style.margin[1] + c->style.margin[3];
            mh += c->style.margin[0] + c->style.margin[2];
            double needed = (row_items > 0 ? st->gap_x : 0.0) + mw;
            if (row_items > 0 && cur_x + needed > inner_avail_w + 0.5) {
                if (cur_x > max_row_w) max_row_w = cur_x;
                if (ch > 0.0) ch += st->gap_y;
                ch += cur_row_h;
                cur_x = mw;
                cur_row_h = mh;
                row_items = 1;
            } else {
                cur_x += needed;
                if (mh > cur_row_h) cur_row_h = mh;
                row_items++;
            }
        }
        if (row_items > 0) {
            if (cur_x > max_row_w) max_row_w = cur_x;
            if (ch > 0.0) ch += st->gap_y;
            ch += cur_row_h;
        }
        cw = max_row_w;
    } else {
        int flow_count = 0;
        for (int i = 0; i < el->child_len; i++) {
            NuiElem *c = el->children[i];
            if (c->style.display == NUI_DISPLAY_NONE || c->style.position == NUI_POS_ABSOLUTE) continue;
            int is_flex_zero = (c->style.flex_grow > 0.0 && c->style.flex_basis.kind == NUI_DIM_PX && c->style.flex_basis.val == 0.0);
            double mw = 0, mh = 0;
            nui_measure_intrinsic(win, c, inner_avail_w, inner_avail_h, &mw, &mh);
            if (st->dir == NUI_DIR_ROW && is_flex_zero && c->style.w.kind == NUI_DIM_AUTO) {
                mw = nui_resolve_dim(c->style.min_w, inner_avail_w, 0.0);
            } else if (st->dir == NUI_DIR_COL && is_flex_zero && c->style.h.kind == NUI_DIM_AUTO) {
                mh = nui_resolve_dim(c->style.min_h, inner_avail_h, 0.0);
            }
            mw += c->style.margin[1] + c->style.margin[3];
            mh += c->style.margin[0] + c->style.margin[2];
            if (st->dir == NUI_DIR_ROW) {
                if (flow_count > 0) cw += st->gap_x;
                cw += mw;
                if (mh > ch) ch = mh;
            } else if (st->dir == NUI_DIR_COL) {
                if (flow_count > 0) ch += st->gap_y;
                ch += mh;
                if (mw > cw) cw = mw;
            } else {
                if (mw > cw) cw = mw;
                if (mh > ch) ch = mh;
            }
            flow_count++;
        }
    }

    double w = explicit_w >= 0.0 ? explicit_w : (cw + pad_h);
    double h = explicit_h >= 0.0 ? explicit_h : (ch + pad_v);
    *out_w = nui_clamp_size(w, st->min_w, st->max_w, avail_w);
    *out_h = nui_clamp_size(h, st->min_h, st->max_h, avail_h);
}

static void nui_layout_elem(NuiWindow *win, NuiElem *el, double x, double y, double w, double h, double parent_abs_x, double parent_abs_y) {
    el->x = x;
    el->y = y;
    el->w = w < 0.0 ? 0.0 : w;
    el->h = h < 0.0 ? 0.0 : h;
    el->abs_x = parent_abs_x + x;
    el->abs_y = parent_abs_y + y;

    const NuiStyle *st = &el->style;
    if (st->display == NUI_DISPLAY_NONE) return;

    double pad_t = st->pad[0], pad_r = st->pad[1], pad_b = st->pad[2], pad_l = st->pad[3];
    double inner_w = nui_fmaxd(0.0, el->w - pad_l - pad_r);
    double inner_h = nui_fmaxd(0.0, el->h - pad_t - pad_b);

    if (el->kind == NUI_KIND_TEXT || ((el->kind == NUI_KIND_BUTTON || el->kind == NUI_KIND_LINK) && el->child_len == 0)) {
        nui_measure_text(win, el->text, st->font_size, st->font_weight, st->font_mono,
                         st->letter_spacing, st->line_height,
                         st->truncate ? -1.0 : inner_w, &el->text_w, &el->text_h);
        el->content_w = el->text_w + pad_l + pad_r;
        el->content_h = el->text_h + pad_t + pad_b;
        return;
    }

    int n = el->child_len;
    if (n == 0) {
        el->content_w = el->w;
        el->content_h = el->h;
        return;
    }

    double child_origin_abs_x = el->abs_x - el->scroll_x;
    double child_origin_abs_y = el->abs_y - el->scroll_y;

    /* Separate normal-flow children from absolute-positioned children */
    int *flow = (int *)malloc((size_t)n * sizeof(int));
    int nf = 0;
    for (int i = 0; i < n; i++) {
        NuiElem *c = el->children[i];
        if (c->style.display == NUI_DISPLAY_NONE) {
            c->x = c->y = c->w = c->h = 0.0;
            continue;
        }
        if (c->style.position == NUI_POS_ABSOLUTE) {
            double cw = nui_resolve_dim(c->style.w, el->w, -1.0);
            double ch = nui_resolve_dim(c->style.h, el->h, -1.0);
            if (cw < 0.0 && c->style.has_left && c->style.has_right) cw = nui_fmaxd(0.0, el->w - c->style.left - c->style.right);
            if (ch < 0.0 && c->style.has_top && c->style.has_bottom) ch = nui_fmaxd(0.0, el->h - c->style.top - c->style.bottom);
            double iw = 0, ih = 0;
            if (cw < 0.0 || ch < 0.0) nui_measure_intrinsic(win, c, cw >= 0.0 ? cw : el->w, ch >= 0.0 ? ch : el->h, &iw, &ih);
            if (cw < 0.0) cw = iw;
            if (ch < 0.0) ch = ih;
            cw = nui_clamp_size(cw, c->style.min_w, c->style.max_w, el->w);
            ch = nui_clamp_size(ch, c->style.min_h, c->style.max_h, el->h);
            double cx = c->style.has_left ? c->style.left : (c->style.has_right ? el->w - c->style.right - cw : 0.0);
            double cy = c->style.has_top  ? c->style.top  : (c->style.has_bottom ? el->h - c->style.bottom - ch : 0.0);
            nui_layout_elem(win, c, cx, cy, cw, ch, el->abs_x, el->abs_y);
        } else {
            flow[nf++] = i;
        }
    }

    double max_content_x = pad_l + pad_r;
    double max_content_y = pad_t + pad_b;

    if (nf > 0 && st->display == NUI_DISPLAY_GRID) {
        int cols = st->grid_cols > 0 ? st->grid_cols : 1;
        double col_w = nui_fmaxd(0.0, (inner_w - st->gap_x * (cols - 1)) / (double)cols);
        int rows = (nf + cols - 1) / cols;
        double cur_y = pad_t;
        for (int r = 0; r < rows; r++) {
            double row_h = 0.0;
            for (int c_idx = 0; c_idx < cols; c_idx++) {
                int fi = r * cols + c_idx;
                if (fi >= nf) break;
                NuiElem *c = el->children[flow[fi]];
                double mw = 0, mh = 0;
                double avail_cw = nui_fmaxd(0.0, col_w - c->style.margin[1] - c->style.margin[3]);
                nui_measure_intrinsic(win, c, avail_cw, inner_h, &mw, &mh);
                double total_h = mh + c->style.margin[0] + c->style.margin[2];
                if (total_h > row_h) row_h = total_h;
            }
            for (int c_idx = 0; c_idx < cols; c_idx++) {
                int fi = r * cols + c_idx;
                if (fi >= nf) break;
                NuiElem *c = el->children[flow[fi]];
                double cx = pad_l + (double)c_idx * (col_w + st->gap_x) + c->style.margin[3];
                double cy = cur_y + c->style.margin[0];
                double cw = nui_fmaxd(0.0, col_w - c->style.margin[1] - c->style.margin[3]);
                double ch = nui_fmaxd(0.0, row_h - c->style.margin[0] - c->style.margin[2]);
                nui_layout_elem(win, c, cx, cy, cw, ch, child_origin_abs_x, child_origin_abs_y);
                if (cx + cw + pad_r > max_content_x) max_content_x = cx + cw + pad_r;
                if (cy + ch + pad_b > max_content_y) max_content_y = cy + ch + pad_b;
            }
            cur_y += row_h + st->gap_y;
        }
    } else if (nf > 0 && st->dir == NUI_DIR_STACK) {
        /* ZStack: overlay all flow children inside container bounds */
        for (int fi = 0; fi < nf; fi++) {
            NuiElem *c = el->children[flow[fi]];
            double cw = nui_resolve_dim(c->style.w, inner_w, -1.0);
            double ch = nui_resolve_dim(c->style.h, inner_h, -1.0);
            double iw = 0, ih = 0;
            if (cw < 0.0 || ch < 0.0) nui_measure_intrinsic(win, c, inner_w, inner_h, &iw, &ih);
            int al = (c->style.align_self != NUI_ALIGN_AUTO) ? c->style.align_self : st->align_items;
            if (cw < 0.0) cw = (al == NUI_ALIGN_STRETCH) ? inner_w : iw;
            if (ch < 0.0) ch = (al == NUI_ALIGN_STRETCH) ? inner_h : ih;
            cw = nui_clamp_size(cw, c->style.min_w, c->style.max_w, inner_w);
            ch = nui_clamp_size(ch, c->style.min_h, c->style.max_h, inner_h);
            double cx = pad_l + c->style.margin[3];
            double cy = pad_t + c->style.margin[0];
            if (st->justify == NUI_JUSTIFY_CENTER) cx = pad_l + (inner_w - cw) * 0.5;
            else if (st->justify == NUI_JUSTIFY_END) cx = pad_l + inner_w - cw - c->style.margin[1];
            if (al == NUI_ALIGN_CENTER) cy = pad_t + (inner_h - ch) * 0.5;
            else if (al == NUI_ALIGN_END) cy = pad_t + inner_h - ch - c->style.margin[2];
            nui_layout_elem(win, c, cx, cy, cw, ch, child_origin_abs_x, child_origin_abs_y);
            if (cx + cw + pad_r > max_content_x) max_content_x = cx + cw + pad_r;
            if (cy + ch + pad_b > max_content_y) max_content_y = cy + ch + pad_b;
        }
    } else if (nf > 0) {
        /* Flexbox Row / Column layout (supports grow, shrink, wrap, justify, align, gap, scroll!) */
        int is_row = (st->dir == NUI_DIR_ROW);
        double main_avail = is_row ? inner_w : inner_h;
        double cross_avail = is_row ? inner_h : inner_w;
        double main_gap = is_row ? st->gap_x : st->gap_y;
        double cross_gap = is_row ? st->gap_y : st->gap_x;
        int scrollable_main = is_row ? (st->overflow_x == NUI_OVERFLOW_SCROLL) : (st->overflow_y == NUI_OVERFLOW_SCROLL);

        double *base_main = (double *)calloc((size_t)nf, sizeof(double));
        double *base_cross = (double *)calloc((size_t)nf, sizeof(double));
        double *margin_main = (double *)calloc((size_t)nf, sizeof(double));
        double *margin_cross = (double *)calloc((size_t)nf, sizeof(double));

        for (int fi = 0; fi < nf; fi++) {
            NuiElem *c = el->children[flow[fi]];
            double mw = 0, mh = 0;
            double pass_w = is_row ? inner_w : nui_fmaxd(0.0, inner_w - c->style.margin[1] - c->style.margin[3]);
            double pass_h = is_row ? nui_fmaxd(0.0, inner_h - c->style.margin[0] - c->style.margin[2]) : inner_h;
            nui_measure_intrinsic(win, c, pass_w, pass_h, &mw, &mh);
            if (is_row) {
                double b = nui_resolve_dim(c->style.flex_basis, main_avail, -1.0);
                base_main[fi] = (b >= 0.0 && c->style.w.kind == NUI_DIM_AUTO) ? b : mw;
                base_cross[fi] = mh;
                margin_main[fi] = c->style.margin[1] + c->style.margin[3];
                margin_cross[fi] = c->style.margin[0] + c->style.margin[2];
            } else {
                double b = nui_resolve_dim(c->style.flex_basis, main_avail, -1.0);
                base_main[fi] = (b >= 0.0 && c->style.h.kind == NUI_DIM_AUTO) ? b : mh;
                base_cross[fi] = mw;
                margin_main[fi] = c->style.margin[0] + c->style.margin[2];
                margin_cross[fi] = c->style.margin[1] + c->style.margin[3];
            }
        }

        /* Partition into flex lines (single line unless `flex-wrap`) */
        int line_start = 0;
        double cross_cursor = is_row ? pad_t : pad_l;

        while (line_start < nf) {
            int line_end = line_start + 1;
            double line_used = base_main[line_start] + margin_main[line_start];
            if (st->wrap) {
                while (line_end < nf) {
                    double next_sz = base_main[line_end] + margin_main[line_end] + main_gap;
                    if (line_used + next_sz > main_avail + 0.5) break;
                    line_used += next_sz;
                    line_end++;
                }
            } else {
                while (line_end < nf) {
                    line_used += base_main[line_end] + margin_main[line_end] + main_gap;
                    line_end++;
                }
            }

            int lcount = line_end - line_start;
            double free_space = main_avail - line_used;
            double *final_main = (double *)malloc((size_t)lcount * sizeof(double));
            for (int k = 0; k < lcount; k++) final_main[k] = base_main[line_start + k];

            if (free_space > 0.0) {
                double total_grow = 0.0;
                for (int k = 0; k < lcount; k++) total_grow += el->children[flow[line_start + k]]->style.flex_grow;
                if (total_grow > 0.0) {
                    for (int k = 0; k < lcount; k++) {
                        NuiElem *c = el->children[flow[line_start + k]];
                        if (c->style.flex_grow > 0.0) {
                            final_main[k] += free_space * (c->style.flex_grow / total_grow);
                            final_main[k] = is_row
                                ? nui_clamp_size(final_main[k], c->style.min_w, c->style.max_w, main_avail)
                                : nui_clamp_size(final_main[k], c->style.min_h, c->style.max_h, main_avail);
                        }
                    }
                }
            } else if (free_space < 0.0 && !scrollable_main) {
                double total_shrink_w = 0.0;
                for (int k = 0; k < lcount; k++) {
                    NuiElem *c = el->children[flow[line_start + k]];
                    total_shrink_w += c->style.flex_shrink * nui_fmaxd(1.0, final_main[k]);
                }
                if (total_shrink_w > 0.0) {
                    double deficit = -free_space;
                    for (int k = 0; k < lcount; k++) {
                        NuiElem *c = el->children[flow[line_start + k]];
                        double w_factor = c->style.flex_shrink * nui_fmaxd(1.0, final_main[k]);
                        if (w_factor > 0.0) {
                            final_main[k] -= deficit * (w_factor / total_shrink_w);
                            final_main[k] = is_row
                                ? nui_clamp_size(final_main[k], c->style.min_w, c->style.max_w, main_avail)
                                : nui_clamp_size(final_main[k], c->style.min_h, c->style.max_h, main_avail);
                        }
                    }
                }
            }

            /* Recompute remaining space & line cross size */
            double used_after = (double)(lcount - 1) * main_gap;
            double line_cross = 0.0;
            for (int k = 0; k < lcount; k++) {
                NuiElem *c = el->children[flow[line_start + k]];
                used_after += final_main[k] + margin_main[line_start + k];
                double cc = base_cross[line_start + k];
                /* Re-measure wrapped text or container height if width changed in row */
                if (is_row && c->style.h.kind == NUI_DIM_AUTO) {
                    if (c->kind == NUI_KIND_TEXT) {
                        double tw = 0, th = 0;
                        double inner_tw = nui_fmaxd(0.0, final_main[k] - c->style.pad[1] - c->style.pad[3]);
                        nui_measure_text(win, c->text, c->style.font_size, c->style.font_weight, c->style.font_mono, c->style.letter_spacing, c->style.line_height, inner_tw, &tw, &th);
                        cc = th + c->style.pad[0] + c->style.pad[2];
                        base_cross[line_start + k] = cc;
                    } else if (c->child_len > 0 && nui_fabsd(final_main[k] - base_main[line_start + k]) > 1.0) {
                        double rw = 0, rh = 0;
                        nui_measure_intrinsic(win, c, final_main[k], inner_h, &rw, &rh);
                        cc = rh;
                        base_cross[line_start + k] = cc;
                    }
                }
                double total_c = cc + margin_cross[line_start + k];
                if (total_c > line_cross) line_cross = total_c;
            }
            if (!st->wrap) {
                /* Single-line flex container cross size is bounded by container's cross_avail */
                if (cross_avail > 0.0) line_cross = cross_avail;
            }

            double rem = nui_fmaxd(0.0, main_avail - used_after);
            double main_cursor = is_row ? pad_l : pad_t;
            double extra_gap = 0.0;
            if (st->justify == NUI_JUSTIFY_CENTER) { main_cursor += rem * 0.5; }
            else if (st->justify == NUI_JUSTIFY_END) { main_cursor += rem; }
            else if (st->justify == NUI_JUSTIFY_BETWEEN && lcount > 1) { extra_gap = rem / (double)(lcount - 1); }
            else if (st->justify == NUI_JUSTIFY_AROUND && lcount > 0) { extra_gap = rem / (double)lcount; main_cursor += extra_gap * 0.5; }
            else if (st->justify == NUI_JUSTIFY_EVENLY && lcount > 0) { extra_gap = rem / (double)(lcount + 1); main_cursor += extra_gap; }

            for (int k = 0; k < lcount; k++) {
                NuiElem *c = el->children[flow[line_start + k]];
                int al = (c->style.align_self != NUI_ALIGN_AUTO) ? c->style.align_self : st->align_items;
                double cm = final_main[k];
                double cc = base_cross[line_start + k];
                int cross_auto = is_row ? (c->style.h.kind == NUI_DIM_AUTO) : (c->style.w.kind == NUI_DIM_AUTO);
                if (al == NUI_ALIGN_STRETCH && cross_auto) {
                    cc = nui_fmaxd(0.0, line_cross - margin_cross[line_start + k]);
                    cc = is_row
                        ? nui_clamp_size(cc, c->style.min_h, c->style.max_h, cross_avail)
                        : nui_clamp_size(cc, c->style.min_w, c->style.max_w, cross_avail);
                }

                double cross_off = 0.0;
                double avail_for_item = nui_fmaxd(0.0, line_cross - margin_cross[line_start + k]);
                if (al == NUI_ALIGN_CENTER) cross_off = (avail_for_item - cc) * 0.5;
                else if (al == NUI_ALIGN_END) cross_off = avail_for_item - cc;

                double cx, cy, cw, ch;
                if (is_row) {
                    cx = main_cursor + c->style.margin[3];
                    cy = cross_cursor + c->style.margin[0] + cross_off;
                    cw = cm;
                    ch = cc;
                    main_cursor += cm + margin_main[line_start + k] + main_gap + extra_gap;
                } else {
                    cx = cross_cursor + c->style.margin[3] + cross_off;
                    cy = main_cursor + c->style.margin[0];
                    cw = cc;
                    ch = cm;
                    main_cursor += cm + margin_main[line_start + k] + main_gap + extra_gap;
                }

                nui_layout_elem(win, c, cx, cy, cw, ch, child_origin_abs_x, child_origin_abs_y);
                if (cx + cw + pad_r > max_content_x) max_content_x = cx + cw + pad_r;
                if (cy + ch + pad_b > max_content_y) max_content_y = cy + ch + pad_b;
            }

            cross_cursor += line_cross + cross_gap;
            free(final_main);
            line_start = line_end;
        }

        free(base_main);
        free(base_cross);
        free(margin_main);
        free(margin_cross);
    }

    free(flow);
    el->content_w = nui_fmaxd(el->w, max_content_x);
    el->content_h = nui_fmaxd(el->h, max_content_y);
    double max_sx = nui_fmaxd(0.0, el->content_w - el->w);
    double max_sy = nui_fmaxd(0.0, el->content_h - el->h);
    el->scroll_x = nui_clampd(el->scroll_x, 0.0, max_sx);
    el->scroll_y = nui_clampd(el->scroll_y, 0.0, max_sy);
}

static void nui_win_perform_layout(NuiWindow *win) {
    if (!win || !win->root) return;
    nui_layout_elem(win, win->root, 0.0, 0.0, (double)win->width, (double)win->height, 0.0, 0.0);
    win->layout_dirty = 0;
    if (!win->headless) nui_plat_win_sync_natives(win);
}

/* ---------- Animation Stepping ---------- */

static int nui_step_elem_anims(NuiElem *el, double dt_ms) {
    if (!el) return 0;
    int any = 0;
    any |= nui_anim_step(&el->a_bg_r, dt_ms);
    any |= nui_anim_step(&el->a_bg_g, dt_ms);
    any |= nui_anim_step(&el->a_bg_b, dt_ms);
    any |= nui_anim_step(&el->a_bg_a, dt_ms);
    any |= nui_anim_step(&el->a_bd_r, dt_ms);
    any |= nui_anim_step(&el->a_bd_g, dt_ms);
    any |= nui_anim_step(&el->a_bd_b, dt_ms);
    any |= nui_anim_step(&el->a_bd_a, dt_ms);
    any |= nui_anim_step(&el->a_fg_r, dt_ms);
    any |= nui_anim_step(&el->a_fg_g, dt_ms);
    any |= nui_anim_step(&el->a_fg_b, dt_ms);
    any |= nui_anim_step(&el->a_fg_a, dt_ms);
    any |= nui_anim_step(&el->a_opacity, dt_ms);
    any |= nui_anim_step(&el->a_scale, dt_ms);
    any |= nui_anim_step(&el->a_tx, dt_ms);
    any |= nui_anim_step(&el->a_ty, dt_ms);
    any |= nui_anim_step(&el->a_rot, dt_ms);
    any |= nui_anim_step(&el->a_radius, dt_ms);
    any |= nui_anim_step(&el->a_thumb, dt_ms);
    for (int i = 0; i < el->child_len; i++) {
        any |= nui_step_elem_anims(el->children[i], dt_ms);
    }
    return any;
}

static int64_t nui_count_active_anims(NuiElem *el) {
    if (!el) return 0;
    int64_t c = el->a_bg_r.active + el->a_bg_g.active + el->a_bg_b.active + el->a_bg_a.active +
                el->a_bd_r.active + el->a_bd_g.active + el->a_bd_b.active + el->a_bd_a.active +
                el->a_fg_r.active + el->a_fg_g.active + el->a_fg_b.active + el->a_fg_a.active +
                el->a_opacity.active + el->a_scale.active + el->a_tx.active + el->a_ty.active +
                el->a_rot.active + el->a_radius.active + el->a_thumb.active;
    for (int i = 0; i < el->child_len; i++) c += nui_count_active_anims(el->children[i]);
    return c;
}

/* ---------- Reactive Re-Render Pipeline ---------- */

static void nui_win_rebuild(NuiWindow *win) {
    if (!win || !win->render_cb) return;
    win->render_count++;
    int style_mark = win->frame_style_len;
    NuiWindow *prev_track = g_nui_tracking_win;
    g_nui_tracking_win = win;
    int64_t raw = nui_call_closure0(win->render_cb);
    g_nui_tracking_win = prev_track;

    GraceUiNode *tree = (GraceUiNode *)(uintptr_t)raw;
    win->dirty = 0;
    win->root = nui_reconcile(win, win->root, tree, NULL, NULL);
    if (tree) grace_ui_free(tree);
    nui_win_sweep_frame_styles(win, style_mark);
    nui_win_perform_layout(win);
    if (win->router && win->router->pending_scroll_restore) {
        NuiElem *sc = nui_find_primary_scroll(win->root);
        if (sc) {
            double max_sx = nui_fmaxd(0.0, sc->content_w - sc->w);
            double max_sy = nui_fmaxd(0.0, sc->content_h - sc->h);
            sc->scroll_x = nui_clampd(win->router->pending_scroll_x, 0.0, max_sx);
            sc->scroll_y = nui_clampd(win->router->pending_scroll_y, 0.0, max_sy);
            sc->scroll_gen++;
            nui_win_perform_layout(win);
        }
        win->router->pending_scroll_restore = 0;
    }
    if (!win->headless) {
        if (nui_count_active_anims(win->root) > 0) nui_plat_win_ensure_anim(win);
        nui_plat_win_request_redraw(win);
    }
}

static void nui_win_mark_dirty(NuiWindow *win) {
    if (!win || win->closed) return;
    win->dirty = 1;
    if (g_nui_batch_depth > 0) {
        g_nui_batch_dirty = 1;
        return;
    }
    if (!win->headless && win->plat_win) {
        nui_plat_win_request_redraw(win);
    }
}

/* Called right before painting a frame (by GTK4/AppKit or headless step) */
static void nui_win_prepare_frame(NuiWindow *win) {
    if (!win) return;
    if (win->dirty && win->render_cb) {
        nui_win_rebuild(win);
    } else if (win->layout_dirty && win->root) {
        nui_win_perform_layout(win);
    }
}

/* Called from platform frame clock (`dt_ms`) */
static int nui_win_tick_animations(NuiWindow *win, double dt_ms) {
    if (!win) return 0;
    if (win->dirty && win->render_cb) nui_win_rebuild(win);
    int still = nui_step_elem_anims(win->root, dt_ms);
    if (still && !win->headless) nui_plat_win_request_redraw(win);
    return still || (nui_count_active_anims(win->root) > 0);
}

/* ---------- Tree Lookup & Canvas Recording ---------- */

static NuiElem *nui_find_by_id(NuiElem *el, const char *id) {
    if (!el || !id || !id[0]) return NULL;
    if (el->id && strcmp(el->id, id) == 0) return el;
    for (int i = 0; i < el->child_len; i++) {
        NuiElem *f = nui_find_by_id(el->children[i], id);
        if (f) return f;
    }
    return NULL;
}

static int64_t nui_count_nodes(NuiElem *el) {
    if (!el) return 0;
    int64_t c = 1;
    for (int i = 0; i < el->child_len; i++) c += nui_count_nodes(el->children[i]);
    return c;
}

static void nui_record_canvas(NuiElem *el) {
    if (!el || el->kind != NUI_KIND_CANVAS) return;
    nui_canvas_reset(&el->canvas, el->w, el->h);
    if (el->source && nui_has_fn_prop(el->source, "on_draw")) {
        nui_call_fn_prop(el->source, "on_draw", (int64_t)(uintptr_t)&el->canvas);
    }
}

/* ---------- Hit Testing & Input Dispatch ---------- */

static NuiElem *nui_hit_test_rec(NuiElem *el, double x, double y) {
    if (!el || el->style.display == NUI_DISPLAY_NONE || el->style.pointer_none) return NULL;
    int inside = (x >= el->abs_x && x <= el->abs_x + el->w && y >= el->abs_y && y <= el->abs_y + el->h);
    if (!inside && (el->style.overflow_x != NUI_OVERFLOW_VISIBLE || el->style.overflow_y != NUI_OVERFLOW_VISIBLE)) {
        return NULL;
    }

    /* Search children front-to-back (highest z_index / later sibling first) */
    NuiElem *best = NULL;
    int best_z = -2147483647;
    for (int i = el->child_len - 1; i >= 0; i--) {
        NuiElem *c = el->children[i];
        NuiElem *hit = nui_hit_test_rec(c, x, y);
        if (hit && c->style.z_index >= best_z) {
            best = hit;
            best_z = c->style.z_index;
        }
    }
    if (best) return best;
    return inside ? el : NULL;
}

static NuiElem *nui_find_clickable(NuiElem *el) {
    while (el) {
        if (el->disabled) return NULL;
        if (el->kind == NUI_KIND_BUTTON || el->kind == NUI_KIND_LINK || el->kind == NUI_KIND_SWITCH ||
            el->kind == NUI_KIND_CHECKBOX || el->kind == NUI_KIND_SLIDER ||
            el->kind == NUI_KIND_INPUT || el->kind == NUI_KIND_TEXTAREA ||
            (el->source && (nui_has_fn_prop(el->source, "on_click") || nui_has_fn_prop(el->source, "on_press") ||
                            nui_has_fn_prop(el->source, "on_toggle") || nui_has_fn_prop(el->source, "on_slide")))) {
            return el;
        }
        el = el->parent;
    }
    return NULL;
}

static void nui_update_slider_from_x(NuiWindow *win, NuiElem *el, double x) {
    if (!el || el->kind != NUI_KIND_SLIDER || el->w <= 1.0) return;
    double pad = 8.0;
    double t = nui_clampd((x - (el->abs_x + pad)) / nui_fmaxd(1.0, el->w - pad * 2.0), 0.0, 1.0);
    double v = el->slider_min + t * (el->slider_max - el->slider_min);
    el->slider_val = v;
    nui_sync_anim_targets(el);
    if (el->source && nui_has_fn_prop(el->source, "on_slide")) {
        nui_call_fn_prop(el->source, "on_slide", nui_f64_to_bits(v));
    }
    if (!win->headless) nui_plat_win_request_redraw(win);
}

static void nui_dispatch_hover(NuiWindow *win, double x, double y) {
    if (!win || !win->root) return;
    nui_win_prepare_frame(win);
    if (win->dragging_slider) {
        nui_update_slider_from_x(win, win->dragging_slider, x);
        return;
    }
    NuiElem *hit = nui_hit_test_rec(win->root, x, y);
    NuiElem *target = nui_find_clickable(hit);
    if (!target) target = hit;

    if (win->hovered_el != target) {
        NuiElem *old = win->hovered_el;
        win->hovered_el = target;
        if (old) {
            old->hovered = 0;
            nui_resolve_elem_style(win, old, old->parent ? &old->parent->style : NULL);
            if (old->source && nui_has_fn_prop(old->source, "on_hover")) {
                nui_call_fn_prop(old->source, "on_hover", 0);
            }
        }
        if (target) {
            target->hovered = 1;
            nui_resolve_elem_style(win, target, target->parent ? &target->parent->style : NULL);
            if (target->source && nui_has_fn_prop(target->source, "on_hover")) {
                nui_call_fn_prop(target->source, "on_hover", 1);
            }
            if (target->kind == NUI_KIND_LINK && !target->is_external && target->href && target->href[0]) {
                NuiRouter *lr = win->router ? win->router : (win->app && win->app->router ? win->app->router : g_nui_active_router);
                if (lr && lr->root_route && lr->preload_mode == 1) {
                    const char *pl = target->source ? nui_node_prop_ref(target->source, "preload") : NULL;
                    if (!pl || strcmp(pl, "off") != 0) {
                        grace_nui_router_preload(lr, target->href);
                    }
                }
            }
        }
        if (!win->headless) {
            if (nui_count_active_anims(win->root) > 0) nui_plat_win_ensure_anim(win);
            nui_plat_win_request_redraw(win);
        }
    }
}

static void nui_dispatch_pointer_down(NuiWindow *win, double x, double y) {
    if (!win || !win->root) return;
    nui_win_prepare_frame(win);
    NuiElem *hit = nui_hit_test_rec(win->root, x, y);
    NuiElem *target = nui_find_clickable(hit);
    win->pressed_el = target;
    if (target) {
        target->pressed = 1;
        nui_resolve_elem_style(win, target, target->parent ? &target->parent->style : NULL);
        if (target->kind == NUI_KIND_SLIDER) {
            win->dragging_slider = target;
            nui_update_slider_from_x(win, target, x);
        }
        if (!win->headless) {
            if (nui_count_active_anims(win->root) > 0) nui_plat_win_ensure_anim(win);
            nui_plat_win_request_redraw(win);
        }
    }
}

static int nui_dispatch_activate_target(NuiWindow *win, NuiElem *target, double x, double y) {
    if (!win || !target || target->disabled) return 0;

    /* Update focus */
    if (win->focused_el != target) {
        if (win->focused_el) {
            win->focused_el->focused = 0;
            nui_resolve_elem_style(win, win->focused_el, win->focused_el->parent ? &win->focused_el->parent->style : NULL);
        }
        win->focused_el = target;
        target->focused = 1;
        nui_resolve_elem_style(win, target, target->parent ? &target->parent->style : NULL);
    }

    /* Built-in toggle controls */
    if (target->kind == NUI_KIND_SWITCH || target->kind == NUI_KIND_CHECKBOX) {
        target->checked = !target->checked;
        nui_sync_anim_targets(target);
        if (target->source && nui_has_fn_prop(target->source, "on_toggle")) {
            nui_call_fn_prop(target->source, "on_toggle", target->checked ? 1 : 0);
        }
    }

    NuiEvent ev;
    memset(&ev, 0, sizeof(ev));
    snprintf(ev.kind, sizeof(ev.kind), "click");
    snprintf(ev.target_id, sizeof(ev.target_id), "%s", target->id ? target->id : "");
    ev.x = x;
    ev.y = y;

    NuiRouter *link_router = (target->kind == NUI_KIND_LINK)
        ? (win->router ? win->router : (win->app && win->app->router ? win->app->router : g_nui_active_router))
        : NULL;
    uint64_t link_gen_before = link_router ? link_router->nav_gen : 0;
    int link_had_cb = 0;

    if (target->source && nui_has_fn_prop(target->source, "on_click")) {
        link_had_cb = 1;
        nui_call_fn_prop(target->source, "on_click", (int64_t)(uintptr_t)&ev);
    } else if (target->source && nui_has_fn_prop(target->source, "on_press")) {
        link_had_cb = 1;
        nui_call_fn_prop(target->source, "on_press", (int64_t)(uintptr_t)&ev);
    }

    if (target->kind == NUI_KIND_LINK && target->href && target->href[0]) {
        if (target->is_external) {
            if (!link_had_cb) (void)nui_plat_open_url(target->href);
        } else if (link_router && link_router->nav_gen == link_gen_before) {
            nui_router_apply(link_router, target->href, 1);
        }
    }

    if (win->dirty && win->render_cb) nui_win_rebuild(win);
    else if (!win->headless) {
        if (nui_count_active_anims(win->root) > 0) nui_plat_win_ensure_anim(win);
        nui_plat_win_request_redraw(win);
    }
    return 1;
}

static int nui_dispatch_pointer_up(NuiWindow *win, double x, double y) {
    if (!win || !win->root) return 0;
    win->dragging_slider = NULL;
    NuiElem *pressed = win->pressed_el;
    win->pressed_el = NULL;
    if (pressed) {
        pressed->pressed = 0;
        nui_resolve_elem_style(win, pressed, pressed->parent ? &pressed->parent->style : NULL);
    }

    NuiElem *hit = nui_hit_test_rec(win->root, x, y);
    NuiElem *target = nui_find_clickable(hit);
    if (!target || (pressed && pressed != target)) {
        if (!win->headless) nui_plat_win_request_redraw(win);
        return 0;
    }

    return nui_dispatch_activate_target(win, target, x, y);
}

static void nui_dispatch_scroll(NuiWindow *win, double x, double y, double dx, double dy) {
    if (!win || !win->root) return;
    nui_win_prepare_frame(win);
    NuiElem *hit = nui_hit_test_rec(win->root, x, y);
    while (hit) {
        int can_y = (hit->style.overflow_y == NUI_OVERFLOW_SCROLL) && (hit->content_h > hit->h + 0.5);
        int can_x = (hit->style.overflow_x == NUI_OVERFLOW_SCROLL) && (hit->content_w > hit->w + 0.5);
        if (can_y || can_x) {
            if (can_y) hit->scroll_y = nui_clampd(hit->scroll_y + dy, 0.0, nui_fmaxd(0.0, hit->content_h - hit->h));
            if (can_x) hit->scroll_x = nui_clampd(hit->scroll_x + dx, 0.0, nui_fmaxd(0.0, hit->content_w - hit->w));
            win->layout_dirty = 1;
            nui_win_perform_layout(win);
            if (hit->source && nui_has_fn_prop(hit->source, "on_scroll")) {
                nui_call_fn_prop(hit->source, "on_scroll", nui_f64_to_bits(hit->scroll_y));
            }
            if (!win->headless) nui_plat_win_request_redraw(win);
            return;
        }
        hit = hit->parent;
    }
}

static void nui_dispatch_key(NuiWindow *win, const char *key, const char *text, int64_t mods, int is_down) {
    if (!win) return;
    NuiEvent ev;
    memset(&ev, 0, sizeof(ev));
    snprintf(ev.kind, sizeof(ev.kind), "%s", is_down ? "keydown" : "keyup");
    snprintf(ev.key, sizeof(ev.key), "%s", key ? key : "");
    ev.text = (char *)(text ? text : "");
    ev.mods = mods;
    if (win->focused_el && win->focused_el->id) {
        snprintf(ev.target_id, sizeof(ev.target_id), "%s", win->focused_el->id);
    }
    if (win->focused_el && win->focused_el->source && nui_has_fn_prop(win->focused_el->source, "on_key")) {
        nui_call_fn_prop(win->focused_el->source, "on_key", (int64_t)(uintptr_t)&ev);
    }
    if (win->on_key_cb) {
        nui_call_closure1(win->on_key_cb, (int64_t)(uintptr_t)&ev);
    }
    if (win->dirty && win->render_cb) nui_win_rebuild(win);
}

static void nui_dispatch_input_change(NuiWindow *win, NuiElem *el, const char *new_text) {
    if (!win || !el) return;
    nui_set_str(&el->value, new_text);
    if (el->source) {
        if (nui_has_fn_prop(el->source, "on_change")) {
            nui_call_fn_prop(el->source, "on_change", (int64_t)(uintptr_t)el->value);
        }
        if (nui_has_fn_prop(el->source, "on_input")) {
            nui_call_fn_prop(el->source, "on_input", (int64_t)(uintptr_t)el->value);
        }
    }
    if (win->dirty && win->render_cb) nui_win_rebuild(win);
}

static void nui_dispatch_input_submit(NuiWindow *win, NuiElem *el) {
    if (!win || !el) return;
    if (el->source && nui_has_fn_prop(el->source, "on_submit")) {
        nui_call_fn_prop(el->source, "on_submit", (int64_t)(uintptr_t)(el->value ? el->value : ""));
    }
    if (win->dirty && win->render_cb) nui_win_rebuild(win);
}

static void nui_dispatch_webview_message(NuiWindow *win, NuiElem *el, const char *msg) {
    if (!win || !el) return;
    const char *m = msg ? msg : "";
    if (el->source && nui_has_fn_prop(el->source, "on_message")) {
        nui_call_fn_prop(el->source, "on_message", (int64_t)(uintptr_t)m);
    }
    if (win->dirty && win->render_cb) nui_win_rebuild(win);
}

/* ---------- JSON Layout Dump for Inspector & Tests ---------- */

static void nui_write_layout_json(NuiElem *el, GraceStrBuilder *sb) {
    if (!el) { grace_sb_push_mem(sb, "null", 4); return; }
    grace_sb_push_mem(sb, "{\"tag\":", 7);
    grace_ui_push_json_str(sb, el->tag);
    if (el->id && el->id[0]) {
        grace_sb_push_mem(sb, ",\"id\":", 6);
        grace_ui_push_json_str(sb, el->id);
    }
    char num[160];
    snprintf(num, sizeof(num), ",\"x\":%.2f,\"y\":%.2f,\"w\":%.2f,\"h\":%.2f,\"scroll_y\":%.2f,\"opacity\":%.3f,\"scale\":%.3f",
             el->abs_x, el->abs_y, el->w, el->h, el->scroll_y,
             el->a_opacity.inited ? el->a_opacity.cur : el->style.opacity,
             el->a_scale.inited ? el->a_scale.cur : el->style.scale);
    grace_sb_push_str(sb, num);
    if (el->text && el->text[0]) {
        grace_sb_push_mem(sb, ",\"text\":", 8);
        grace_ui_push_json_str(sb, el->text);
    }
    if (el->child_len > 0) {
        grace_sb_push_mem(sb, ",\"children\":[", 13);
        for (int i = 0; i < el->child_len; i++) {
            if (i > 0) grace_sb_push_byte(sb, ',');
            nui_write_layout_json(el->children[i], sb);
        }
        grace_sb_push_byte(sb, ']');
    }
    grace_sb_push_byte(sb, '}');
}

/* ==========================================================================
 * Public Grace Runtime C ABI (`grace_nui_*`)
 * ========================================================================== */

char *grace_nui_default_backend(void) {
    return nui_strdup(nui_plat_name());
}

void grace_nui_batch(int64_t cb_i64) {
    GraceClosure *cl = (GraceClosure *)(uintptr_t)cb_i64;
    g_nui_batch_depth++;
    nui_call_closure0(cl);
    g_nui_batch_depth--;
    if (g_nui_batch_depth == 0 && g_nui_batch_dirty && g_nui_active_app) {
        g_nui_batch_dirty = 0;
        for (int i = 0; i < g_nui_active_app->win_len; i++) {
            NuiWindow *w = g_nui_active_app->windows[i];
            if (w && w->dirty && !w->headless && w->plat_win) {
                nui_plat_win_request_redraw(w);
            }
        }
    }
}

/* ---------- Color C ABI (`Color`) ---------- */

int64_t grace_nui_color_hex(int64_t rgb) {
    uint32_t u = (uint32_t)rgb;
    return nui_color_pack_u8((int)((u >> 16) & 0xFF), (int)((u >> 8) & 0xFF), (int)(u & 0xFF), 255);
}

int64_t grace_nui_color_hexa(int64_t rgba) {
    uint32_t u = (uint32_t)rgba;
    return nui_color_pack_u8((int)((u >> 24) & 0xFF), (int)((u >> 16) & 0xFF), (int)((u >> 8) & 0xFF), (int)(u & 0xFF));
}

int64_t grace_nui_color_rgb(int64_t r, int64_t g, int64_t b) {
    return nui_color_pack_u8((int)r, (int)g, (int)b, 255);
}

int64_t grace_nui_color_rgba(int64_t r, int64_t g, int64_t b, int64_t a_bits) {
    int a = (int)llround(nui_clampd(nui_bits_to_f64(a_bits), 0.0, 1.0) * 255.0);
    return nui_color_pack_u8((int)r, (int)g, (int)b, a);
}

int64_t grace_nui_color_parse(const char *s) {
    return nui_color_parse_str(s);
}

int64_t grace_nui_color_alpha(int64_t color, int64_t a_bits) {
    uint64_t v = (uint64_t)color;
    int r = (int)((v >> 24) & 0xFF);
    int g = (int)((v >> 16) & 0xFF);
    int b = (int)((v >> 8)  & 0xFF);
    int a = (int)llround(nui_clampd(nui_bits_to_f64(a_bits), 0.0, 1.0) * 255.0);
    return nui_color_pack_u8(r, g, b, a);
}

/* ---------- Immutable Style Builder C ABI (`Style`) ---------- */

static NuiStyleSpec *nui_style_clone(void *sp) {
    NuiStyleSpec *out = (NuiStyleSpec *)calloc(1, sizeof(NuiStyleSpec));
    if (sp) nui_style_spec_copy_into(out, (const NuiStyleSpec *)sp);
    nui_track_frame_style(out);
    return out;
}

static uint8_t nui_parse_justify_str(const char *mode) {
    if (!mode) return NUI_JUSTIFY_START;
    if (strcmp(mode, "center") == 0)  return NUI_JUSTIFY_CENTER;
    if (strcmp(mode, "end") == 0)     return NUI_JUSTIFY_END;
    if (strcmp(mode, "between") == 0) return NUI_JUSTIFY_BETWEEN;
    if (strcmp(mode, "around") == 0)  return NUI_JUSTIFY_AROUND;
    if (strcmp(mode, "evenly") == 0)  return NUI_JUSTIFY_EVENLY;
    return NUI_JUSTIFY_START;
}

static uint8_t nui_parse_align_str(const char *mode, uint8_t fallback) {
    if (!mode) return fallback;
    if (strcmp(mode, "start") == 0)   return NUI_ALIGN_START;
    if (strcmp(mode, "center") == 0)  return NUI_ALIGN_CENTER;
    if (strcmp(mode, "end") == 0)     return NUI_ALIGN_END;
    if (strcmp(mode, "stretch") == 0) return NUI_ALIGN_STRETCH;
    if (strcmp(mode, "auto") == 0)    return NUI_ALIGN_AUTO;
    return fallback;
}

static void nui_style_merge_state_slot(NuiStyleSpec *out, int slot, const NuiStyleBase *src) {
    if (!out || !src || src->mask == 0 || slot < 0 || slot >= NUI_ST_COUNT) return;
    if (!out->states[slot]) {
        out->states[slot] = (NuiStyleBase *)calloc(1, sizeof(NuiStyleBase));
    }
    nui_style_base_merge(out->states[slot], src);
}

void *grace_nui_style_new(void) {
    return nui_style_clone(NULL);
}

void *grace_nui_style_merge(void *a_p, void *b_p) {
    NuiStyleSpec *out = nui_style_clone(a_p);
    const NuiStyleSpec *b = (const NuiStyleSpec *)b_p;
    if (b) {
        nui_style_base_merge(&out->base, &b->base);
        for (int i = 0; i < NUI_ST_COUNT; i++) {
            if (b->states[i]) nui_style_merge_state_slot(out, i, b->states[i]);
        }
    }
    return out;
}

void *grace_nui_style_w(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.w_kind = NUI_DIM_PX; out->base.w_val = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_W);
    return out;
}

void *grace_nui_style_h(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.h_kind = NUI_DIM_PX; out->base.h_val = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_H);
    return out;
}

void *grace_nui_style_size(void *sp, int64_t w_bits, int64_t h_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.w_kind = NUI_DIM_PX; out->base.w_val = (float)nui_bits_to_f64(w_bits);
    out->base.h_kind = NUI_DIM_PX; out->base.h_val = (float)nui_bits_to_f64(h_bits);
    out->base.mask |= NUI_SM(NUI_SB_W) | NUI_SM(NUI_SB_H);
    return out;
}

void *grace_nui_style_w_pct(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.w_kind = NUI_DIM_PCT; out->base.w_val = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_W);
    return out;
}

void *grace_nui_style_h_pct(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.h_kind = NUI_DIM_PCT; out->base.h_val = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_H);
    return out;
}

void *grace_nui_style_w_full(void *sp) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.w_kind = NUI_DIM_PCT; out->base.w_val = 100.0f;
    out->base.mask |= NUI_SM(NUI_SB_W);
    return out;
}

void *grace_nui_style_h_full(void *sp) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.h_kind = NUI_DIM_PCT; out->base.h_val = 100.0f;
    out->base.mask |= NUI_SM(NUI_SB_H);
    return out;
}

void *grace_nui_style_fill(void *sp) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.w_kind = NUI_DIM_PCT; out->base.w_val = 100.0f;
    out->base.h_kind = NUI_DIM_PCT; out->base.h_val = 100.0f;
    out->base.mask |= NUI_SM(NUI_SB_W) | NUI_SM(NUI_SB_H);
    return out;
}

void *grace_nui_style_min_w(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.min_w_kind = NUI_DIM_PX; out->base.min_w_val = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_MIN_W);
    return out;
}

void *grace_nui_style_max_w(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.max_w_kind = NUI_DIM_PX; out->base.max_w_val = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_MAX_W);
    return out;
}

void *grace_nui_style_min_h(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.min_h_kind = NUI_DIM_PX; out->base.min_h_val = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_MIN_H);
    return out;
}

void *grace_nui_style_max_h(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.max_h_kind = NUI_DIM_PX; out->base.max_h_val = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_MAX_H);
    return out;
}

void *grace_nui_style_p(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float v = (float)nui_bits_to_f64(v_bits);
    out->base.pad[0] = out->base.pad[1] = out->base.pad[2] = out->base.pad[3] = v;
    out->base.mask |= NUI_SM(NUI_SB_PT) | NUI_SM(NUI_SB_PR) | NUI_SM(NUI_SB_PB) | NUI_SM(NUI_SB_PL);
    return out;
}

void *grace_nui_style_px(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float v = (float)nui_bits_to_f64(v_bits);
    out->base.pad[1] = out->base.pad[3] = v;
    out->base.mask |= NUI_SM(NUI_SB_PR) | NUI_SM(NUI_SB_PL);
    return out;
}

void *grace_nui_style_py(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float v = (float)nui_bits_to_f64(v_bits);
    out->base.pad[0] = out->base.pad[2] = v;
    out->base.mask |= NUI_SM(NUI_SB_PT) | NUI_SM(NUI_SB_PB);
    return out;
}

void *grace_nui_style_pt(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.pad[0] = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_PT);
    return out;
}

void *grace_nui_style_pr(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.pad[1] = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_PR);
    return out;
}

void *grace_nui_style_pb(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.pad[2] = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_PB);
    return out;
}

void *grace_nui_style_pl(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.pad[3] = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_PL);
    return out;
}

void *grace_nui_style_m(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float v = (float)nui_bits_to_f64(v_bits);
    out->base.margin[0] = out->base.margin[1] = out->base.margin[2] = out->base.margin[3] = v;
    out->base.mask |= NUI_SM(NUI_SB_MT) | NUI_SM(NUI_SB_MR) | NUI_SM(NUI_SB_MB) | NUI_SM(NUI_SB_ML);
    return out;
}

void *grace_nui_style_mx(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float v = (float)nui_bits_to_f64(v_bits);
    out->base.margin[1] = out->base.margin[3] = v;
    out->base.mask |= NUI_SM(NUI_SB_MR) | NUI_SM(NUI_SB_ML);
    return out;
}

void *grace_nui_style_my(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float v = (float)nui_bits_to_f64(v_bits);
    out->base.margin[0] = out->base.margin[2] = v;
    out->base.mask |= NUI_SM(NUI_SB_MT) | NUI_SM(NUI_SB_MB);
    return out;
}

void *grace_nui_style_mt(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.margin[0] = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_MT);
    return out;
}

void *grace_nui_style_mr(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.margin[1] = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_MR);
    return out;
}

void *grace_nui_style_mb(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.margin[2] = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_MB);
    return out;
}

void *grace_nui_style_ml(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.margin[3] = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_ML);
    return out;
}

void *grace_nui_style_gap(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float v = (float)nui_bits_to_f64(v_bits);
    out->base.gap_x = out->base.gap_y = v;
    out->base.mask |= NUI_SM(NUI_SB_GAP_X) | NUI_SM(NUI_SB_GAP_Y);
    return out;
}

void *grace_nui_style_gap_xy(void *sp, int64_t gx_bits, int64_t gy_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.gap_x = (float)nui_bits_to_f64(gx_bits);
    out->base.gap_y = (float)nui_bits_to_f64(gy_bits);
    out->base.mask |= NUI_SM(NUI_SB_GAP_X) | NUI_SM(NUI_SB_GAP_Y);
    return out;
}

void *grace_nui_style_flex(void *sp, int64_t g_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float g = (float)nui_bits_to_f64(g_bits);
    out->base.flex_grow = g;
    out->base.flex_shrink = g > 0.0f ? 1.0f : 0.0f;
    out->base.flex_basis_kind = NUI_DIM_PX;
    out->base.flex_basis_val = 0.0f;
    out->base.mask |= NUI_SM(NUI_SB_FLEX_GROW) | NUI_SM(NUI_SB_FLEX_SHRINK) | NUI_SM(NUI_SB_FLEX_BASIS);
    return out;
}

void *grace_nui_style_grow(void *sp, int64_t g_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.flex_grow = (float)nui_bits_to_f64(g_bits);
    out->base.mask |= NUI_SM(NUI_SB_FLEX_GROW);
    return out;
}

void *grace_nui_style_shrink(void *sp, int64_t g_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.flex_shrink = (float)nui_bits_to_f64(g_bits);
    out->base.mask |= NUI_SM(NUI_SB_FLEX_SHRINK);
    return out;
}

void *grace_nui_style_dir(void *sp, int64_t dir) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.dir = (uint8_t)dir;
    out->base.mask |= NUI_SM(NUI_SB_DIR);
    return out;
}

void *grace_nui_style_wrap(void *sp) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.wrap = 1;
    out->base.mask |= NUI_SM(NUI_SB_WRAP);
    return out;
}

void *grace_nui_style_justify(void *sp, const char *mode) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.justify = nui_parse_justify_str(mode);
    out->base.mask |= NUI_SM(NUI_SB_JUSTIFY);
    return out;
}

void *grace_nui_style_items(void *sp, const char *mode) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.align_items = nui_parse_align_str(mode, NUI_ALIGN_STRETCH);
    out->base.mask |= NUI_SM(NUI_SB_ALIGN_ITEMS);
    return out;
}

void *grace_nui_style_align_self(void *sp, const char *mode) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.align_self = nui_parse_align_str(mode, NUI_ALIGN_AUTO);
    out->base.mask |= NUI_SM(NUI_SB_ALIGN_SELF);
    return out;
}

void *grace_nui_style_center(void *sp) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.justify = NUI_JUSTIFY_CENTER;
    out->base.align_items = NUI_ALIGN_CENTER;
    out->base.mask |= NUI_SM(NUI_SB_JUSTIFY) | NUI_SM(NUI_SB_ALIGN_ITEMS);
    return out;
}

void *grace_nui_style_pos(void *sp, int64_t pos) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.position = pos ? NUI_POS_ABSOLUTE : NUI_POS_RELATIVE;
    out->base.mask |= NUI_SM(NUI_SB_POSITION);
    return out;
}

void *grace_nui_style_top(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.top = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_TOP);
    return out;
}

void *grace_nui_style_right(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.right = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_RIGHT);
    return out;
}

void *grace_nui_style_bottom(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.bottom = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_BOTTOM);
    return out;
}

void *grace_nui_style_left(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.left = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_LEFT);
    return out;
}

void *grace_nui_style_inset(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float v = (float)nui_bits_to_f64(v_bits);
    out->base.top = out->base.right = out->base.bottom = out->base.left = v;
    out->base.mask |= NUI_SM(NUI_SB_TOP) | NUI_SM(NUI_SB_RIGHT) | NUI_SM(NUI_SB_BOTTOM) | NUI_SM(NUI_SB_LEFT);
    return out;
}

void *grace_nui_style_z_index(void *sp, int64_t z) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.z_index = (int32_t)z;
    out->base.mask |= NUI_SM(NUI_SB_Z_INDEX);
    return out;
}

void *grace_nui_style_hidden(void *sp, int64_t v) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.hidden = v ? 1 : 0;
    out->base.mask |= NUI_SM(NUI_SB_HIDDEN);
    return out;
}

void *grace_nui_style_overflow(void *sp, int64_t mode) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.overflow_mode = (uint8_t)mode;
    out->base.mask |= NUI_SM(NUI_SB_OVERFLOW);
    return out;
}

void *grace_nui_style_cursor_pointer(void *sp) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.cursor_pointer = 1;
    out->base.mask |= NUI_SM(NUI_SB_CURSOR_PTR);
    return out;
}

void *grace_nui_style_pointer_none(void *sp) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.pointer_none = 1;
    out->base.mask |= NUI_SM(NUI_SB_POINTER_NONE);
    return out;
}

void *grace_nui_style_bg(void *sp, int64_t col) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.bg = col;
    out->base.mask = (out->base.mask & ~NUI_SM(NUI_SB_GRAD)) | NUI_SM(NUI_SB_BG);
    return out;
}

void *grace_nui_style_bg_gradient(void *sp, int64_t angle_bits, int64_t c1, int64_t c2) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.grad_angle = (float)nui_bits_to_f64(angle_bits);
    out->base.grad_from = c1;
    out->base.grad_to = c2;
    out->base.mask = (out->base.mask & ~NUI_SM(NUI_SB_BG)) | NUI_SM(NUI_SB_GRAD);
    return out;
}

void *grace_nui_style_color(void *sp, int64_t col) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.color = col;
    out->base.mask |= NUI_SM(NUI_SB_COLOR);
    return out;
}

void *grace_nui_style_radius(void *sp, int64_t r_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.radius = (float)nui_bits_to_f64(r_bits);
    out->base.radius_full = 0;
    out->base.mask |= NUI_SM(NUI_SB_RADIUS);
    return out;
}

void *grace_nui_style_radius_full(void *sp) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.radius_full = 1;
    out->base.mask |= NUI_SM(NUI_SB_RADIUS);
    return out;
}

void *grace_nui_style_border(void *sp, int64_t w_bits, int64_t col) {
    NuiStyleSpec *out = nui_style_clone(sp);
    float w = (float)nui_bits_to_f64(w_bits);
    out->base.border_w[0] = out->base.border_w[1] = out->base.border_w[2] = out->base.border_w[3] = w;
    out->base.border_color = col;
    out->base.mask |= NUI_SM(NUI_SB_BORDER_T) | NUI_SM(NUI_SB_BORDER_R) | NUI_SM(NUI_SB_BORDER_B) |
                      NUI_SM(NUI_SB_BORDER_L) | NUI_SM(NUI_SB_BORDER_COLOR);
    return out;
}

void *grace_nui_style_border_side(void *sp, int64_t side, int64_t w_bits, int64_t col) {
    NuiStyleSpec *out = nui_style_clone(sp);
    if (side >= 0 && side <= 3) {
        out->base.border_w[side] = (float)nui_bits_to_f64(w_bits);
        out->base.border_color = col;
        out->base.mask |= NUI_SM(NUI_SB_BORDER_T + (int)side) | NUI_SM(NUI_SB_BORDER_COLOR);
    }
    return out;
}

void *grace_nui_style_border_color(void *sp, int64_t col) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.border_color = col;
    out->base.mask |= NUI_SM(NUI_SB_BORDER_COLOR);
    return out;
}

void *grace_nui_style_shadow(void *sp, int64_t x_bits, int64_t y_bits, int64_t blur_bits, int64_t col) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.shadow_mode = 4;
    out->base.shadow_x = (float)nui_bits_to_f64(x_bits);
    out->base.shadow_y = (float)nui_bits_to_f64(y_bits);
    out->base.shadow_blur = (float)nui_bits_to_f64(blur_bits);
    out->base.shadow_color = col;
    out->base.mask |= NUI_SM(NUI_SB_SHADOW);
    return out;
}

void *grace_nui_style_shadow_preset(void *sp, int64_t preset) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.shadow_mode = (uint8_t)(preset < 0 ? 0 : (preset > 3 ? 3 : preset));
    out->base.mask |= NUI_SM(NUI_SB_SHADOW);
    return out;
}

void *grace_nui_style_font_size(void *sp, int64_t px_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.font_size = (float)nui_bits_to_f64(px_bits);
    out->base.mask |= NUI_SM(NUI_SB_FONT_SIZE);
    return out;
}

void *grace_nui_style_font_weight(void *sp, int64_t w) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.font_weight = (int32_t)w;
    out->base.mask |= NUI_SM(NUI_SB_FONT_WEIGHT);
    return out;
}

void *grace_nui_style_font_mono(void *sp, int64_t mono) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.font_mono = mono ? 1 : 0;
    out->base.mask |= NUI_SM(NUI_SB_FONT_MONO);
    return out;
}

void *grace_nui_style_letter_spacing(void *sp, int64_t em_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.letter_spacing = (float)nui_bits_to_f64(em_bits);
    out->base.mask |= NUI_SM(NUI_SB_LETTER_SPACING);
    return out;
}

void *grace_nui_style_line_height(void *sp, int64_t mul_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.line_height = (float)nui_bits_to_f64(mul_bits);
    out->base.mask |= NUI_SM(NUI_SB_LINE_HEIGHT);
    return out;
}

void *grace_nui_style_font_size_clamp(void *sp, int64_t lo_bits, int64_t vw_bits, int64_t hi_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.fs_clamp.lo = (float)nui_bits_to_f64(lo_bits);
    out->base.fs_clamp.vw = (float)nui_bits_to_f64(vw_bits);
    out->base.fs_clamp.hi = (float)nui_bits_to_f64(hi_bits);
    out->base.fs_clamp.set = 1;
    out->base.mask |= NUI_SM(NUI_SB_FS_CLAMP);
    return out;
}

void *grace_nui_style_px_clamp(void *sp, int64_t lo_bits, int64_t vw_bits, int64_t hi_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.px_clamp.lo = (float)nui_bits_to_f64(lo_bits);
    out->base.px_clamp.vw = (float)nui_bits_to_f64(vw_bits);
    out->base.px_clamp.hi = (float)nui_bits_to_f64(hi_bits);
    out->base.px_clamp.set = 1;
    out->base.mask |= NUI_SM(NUI_SB_PX_CLAMP);
    return out;
}

void *grace_nui_style_pt_clamp(void *sp, int64_t lo_bits, int64_t vw_bits, int64_t hi_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.pt_clamp.lo = (float)nui_bits_to_f64(lo_bits);
    out->base.pt_clamp.vw = (float)nui_bits_to_f64(vw_bits);
    out->base.pt_clamp.hi = (float)nui_bits_to_f64(hi_bits);
    out->base.pt_clamp.set = 1;
    out->base.mask |= NUI_SM(NUI_SB_PT_CLAMP);
    return out;
}

void *grace_nui_style_pb_clamp(void *sp, int64_t lo_bits, int64_t vw_bits, int64_t hi_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.pb_clamp.lo = (float)nui_bits_to_f64(lo_bits);
    out->base.pb_clamp.vw = (float)nui_bits_to_f64(vw_bits);
    out->base.pb_clamp.hi = (float)nui_bits_to_f64(hi_bits);
    out->base.pb_clamp.set = 1;
    out->base.mask |= NUI_SM(NUI_SB_PB_CLAMP);
    return out;
}

void *grace_nui_style_gap_clamp(void *sp, int64_t lo_bits, int64_t vw_bits, int64_t hi_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.gap_clamp.lo = (float)nui_bits_to_f64(lo_bits);
    out->base.gap_clamp.vw = (float)nui_bits_to_f64(vw_bits);
    out->base.gap_clamp.hi = (float)nui_bits_to_f64(hi_bits);
    out->base.gap_clamp.set = 1;
    out->base.mask |= NUI_SM(NUI_SB_GAP_CLAMP);
    return out;
}

void *grace_nui_style_ml_em(void *sp, int64_t em_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.ml_em = (float)nui_bits_to_f64(em_bits);
    out->base.mask |= NUI_SM(NUI_SB_ML_EM);
    return out;
}

void *grace_nui_style_sticky(void *sp, int64_t top_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.sticky_top = (float)nui_bits_to_f64(top_bits);
    out->base.mask |= NUI_SM(NUI_SB_STICKY);
    return out;
}

void *grace_nui_style_text_align(void *sp, const char *align) {
    NuiStyleSpec *out = nui_style_clone(sp);
    if (align && strcmp(align, "center") == 0) out->base.text_align = NUI_TEXT_CENTER;
    else if (align && strcmp(align, "right") == 0) out->base.text_align = NUI_TEXT_RIGHT;
    else out->base.text_align = NUI_TEXT_LEFT;
    out->base.mask |= NUI_SM(NUI_SB_TEXT_ALIGN);
    return out;
}

void *grace_nui_style_truncate(void *sp) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.truncate = 1;
    out->base.mask |= NUI_SM(NUI_SB_TRUNCATE);
    return out;
}

void *grace_nui_style_opacity(void *sp, int64_t a_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.opacity = (float)nui_clampd(nui_bits_to_f64(a_bits), 0.0, 1.0);
    out->base.mask |= NUI_SM(NUI_SB_OPACITY);
    return out;
}

void *grace_nui_style_scale(void *sp, int64_t v_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.scale = (float)nui_bits_to_f64(v_bits);
    out->base.mask |= NUI_SM(NUI_SB_SCALE);
    return out;
}

void *grace_nui_style_translate(void *sp, int64_t x_bits, int64_t y_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.translate_x = (float)nui_bits_to_f64(x_bits);
    out->base.translate_y = (float)nui_bits_to_f64(y_bits);
    out->base.mask |= NUI_SM(NUI_SB_TRANSLATE);
    return out;
}

void *grace_nui_style_rotate(void *sp, int64_t deg_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.rotate_deg = (float)nui_bits_to_f64(deg_bits);
    out->base.mask |= NUI_SM(NUI_SB_ROTATE);
    return out;
}

void *grace_nui_style_transition(void *sp, int64_t ms_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.transition_ms = (float)nui_bits_to_f64(ms_bits);
    out->base.mask |= NUI_SM(NUI_SB_TRANSITION);
    return out;
}

void *grace_nui_style_spring(void *sp, int64_t stiff_bits, int64_t damp_bits) {
    NuiStyleSpec *out = nui_style_clone(sp);
    out->base.use_spring = 1;
    out->base.spring_stiffness = (float)nui_bits_to_f64(stiff_bits);
    out->base.spring_damping = (float)nui_bits_to_f64(damp_bits);
    out->base.mask |= NUI_SM(NUI_SB_SPRING);
    return out;
}

void *grace_nui_style_state(void *sp, int64_t kind, void *sub_p) {
    NuiStyleSpec *out = nui_style_clone(sp);
    const NuiStyleSpec *sub = (const NuiStyleSpec *)sub_p;
    if (!sub || kind < 0 || kind > 4) return out;
    nui_style_merge_state_slot(out, (int)kind, &sub->base);
    if (kind == NUI_ST_DARK) {
        if (sub->states[NUI_ST_HOVER])  nui_style_merge_state_slot(out, NUI_ST_DARK_HOVER,  sub->states[NUI_ST_HOVER]);
        if (sub->states[NUI_ST_ACTIVE]) nui_style_merge_state_slot(out, NUI_ST_DARK_ACTIVE, sub->states[NUI_ST_ACTIVE]);
        if (sub->states[NUI_ST_FOCUS])  nui_style_merge_state_slot(out, NUI_ST_DARK_FOCUS,  sub->states[NUI_ST_FOCUS]);
    } else if (kind == NUI_ST_LIGHT) {
        if (sub->states[NUI_ST_HOVER])  nui_style_merge_state_slot(out, NUI_ST_LIGHT_HOVER,  sub->states[NUI_ST_HOVER]);
        if (sub->states[NUI_ST_ACTIVE]) nui_style_merge_state_slot(out, NUI_ST_LIGHT_ACTIVE, sub->states[NUI_ST_ACTIVE]);
        if (sub->states[NUI_ST_FOCUS])  nui_style_merge_state_slot(out, NUI_ST_LIGHT_FOCUS,  sub->states[NUI_ST_FOCUS]);
    }
    return out;
}

/* ---------- App ---------- */

void *grace_nui_app_new(const char *name) {
    NuiApp *app = (NuiApp *)calloc(1, sizeof(NuiApp));
    app->name = nui_strdup(name && name[0] ? name : "Grace App");
    app->next_timer_id = 1;
    g_nui_active_app = app;
    return app;
}

void *grace_nui_app_window(void *app_p, const char *title, int64_t w, int64_t h) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return NULL;
    NuiWindow *win = (NuiWindow *)calloc(1, sizeof(NuiWindow));
    win->app = app;
    win->title = nui_strdup(title && title[0] ? title : app->name);
    win->http_status = 200;
    win->width = w > 0 ? w : 960;
    win->height = h > 0 ? h : 640;
    win->scale = 1.0;
    win->resizable = 1;
    win->decorated = 1;
    win->dirty = 1;
    if (app->win_len >= app->win_cap) {
        app->win_cap = app->win_cap ? app->win_cap * 2 : 4;
        app->windows = (NuiWindow **)realloc(app->windows, (size_t)app->win_cap * sizeof(NuiWindow *));
    }
    app->windows[app->win_len++] = win;
    return win;
}

void grace_nui_app_set_theme(void *app_p, const char *mode) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app || !mode) return;
    if (strcmp(mode, "dark") == 0) app->theme_override = 1;
    else if (strcmp(mode, "light") == 0) app->theme_override = 2;
    else app->theme_override = 0;
    for (int i = 0; i < app->win_len; i++) {
        if (app->windows[i]) {
            nui_win_mark_dirty(app->windows[i]);
            if (app->windows[i]->root) nui_resolve_tree_styles(app->windows[i], app->windows[i]->root, NULL);
        }
    }
}

int64_t grace_nui_app_is_dark(void *app_p) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return 1;
    if (app->theme_override == 1) return 1;
    if (app->theme_override == 2) return 0;
    return nui_plat_is_dark(app) ? 1 : 0;
}

char *grace_nui_app_clipboard_get(void *app_p) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return nui_strdup("");
    if (app->headless_only) return nui_strdup(app->headless_clipboard ? app->headless_clipboard : "");
    return nui_plat_clipboard_get(app);
}

void grace_nui_app_clipboard_set(void *app_p, const char *text) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return;
    free(app->headless_clipboard);
    app->headless_clipboard = nui_strdup(text);
    if (!app->headless_only) nui_plat_clipboard_set(app, text ? text : "");
}

int64_t grace_nui_app_open_url(void *app_p, const char *url) {
    (void)app_p;
    if (!url || !url[0]) return 0;
    return nui_plat_open_url(url) ? 1 : 0;
}

char *grace_nui_app_backend(void *app_p) {
    NuiApp *app = (NuiApp *)app_p;
    if (nui_is_ssr_mode()) return nui_strdup("ssr");
    if (app && app->headless_only) return nui_strdup("headless");
    return nui_strdup(nui_plat_name());
}

int64_t grace_nui_app_is_ssr(void *app_p) {
    (void)app_p;
    return nui_is_ssr_mode() ? 1 : 0;
}

int64_t grace_nui_app_is_webview_available(void *app_p) {
    (void)app_p;
    if (nui_is_ssr_mode()) return 1;
    return nui_plat_webview_available() ? 1 : 0;
}

static int64_t nui_app_add_timer(NuiApp *app, int64_t ms, int64_t cb_i64, int repeating) {
    if (!app || !cb_i64) return 0;
    NuiTimer *t = (NuiTimer *)calloc(1, sizeof(NuiTimer));
    t->id = app->next_timer_id++;
    t->interval_ms = ms > 0 ? ms : 1;
    t->repeating = repeating;
    t->cb = (GraceClosure *)(uintptr_t)cb_i64;
    t->app = app;
    if (app->timer_len >= app->timer_cap) {
        app->timer_cap = app->timer_cap ? app->timer_cap * 2 : 8;
        app->timers = (NuiTimer **)realloc(app->timers, (size_t)app->timer_cap * sizeof(NuiTimer *));
    }
    app->timers[app->timer_len++] = t;
    if (app->plat_inited && !app->headless_only) nui_plat_schedule_timer(app, t);
    return t->id;
}

int64_t grace_nui_app_on_interval(void *app_p, int64_t ms, int64_t cb_i64) {
    return nui_app_add_timer((NuiApp *)app_p, ms, cb_i64, 1);
}

int64_t grace_nui_app_after(void *app_p, int64_t ms, int64_t cb_i64) {
    return nui_app_add_timer((NuiApp *)app_p, ms, cb_i64, 0);
}

void grace_nui_app_cancel_timer(void *app_p, int64_t id) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return;
    for (int i = 0; i < app->timer_len; i++) {
        if (app->timers[i] && app->timers[i]->id == id) {
            app->timers[i]->cancelled = 1;
            nui_plat_cancel_timer(app, app->timers[i]);
        }
    }
}

static int nui_detect_bundled_public_dir(char *out, size_t cap) {
#ifndef __wasm__
    char *arg0 = grace_sys_arg(0);
    if (arg0 && arg0[0]) {
        const char *sl = strrchr(arg0, '/');
        if (sl) {
            size_t dlen = (size_t)(sl - arg0);
            if (dlen > 0 && dlen + 20 < cap) {
                memcpy(out, arg0, dlen);
                snprintf(out + dlen, cap - dlen, "/public");
                char probe[2048];
                snprintf(probe, sizeof(probe), "%s/app.wasm", out);
                struct stat st;
                if (stat(probe, &st) == 0 && S_ISREG(st.st_mode)) {
                    free(arg0);
                    return 1;
                }
            }
        }
        free(arg0);
    }
    if (getenv("PORT")) {
        struct stat st;
        if (stat("public/app.wasm", &st) == 0 && S_ISREG(st.st_mode)) {
            snprintf(out, cap, "public");
            return 1;
        }
    }
#else
    (void)out; (void)cap;
#endif
    return 0;
}

int64_t grace_nui_app_run(void *app_p) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return 1;
    const char *ssr_out = getenv("GRACE_SSR_OUT");
    if (ssr_out && ssr_out[0]) {
        const char *js_url = getenv("GRACE_SSR_JS");
        const char *wasm_url = getenv("GRACE_SSR_WASM");
        if (!js_url) js_url = "/grace_web.js";
        if (!wasm_url) wasm_url = "/app.wasm";
        int64_t n = grace_nui_app_prerender(app_p, ssr_out, js_url, wasm_url);
        if (getenv("GRACE_SSR_REPORT")) {
            printf("GRACE_SSR_PAGES=%lld\n", (long long)n);
            fflush(stdout);
        }
        return n > 0 ? 0 : 1;
    }
#ifndef __wasm__
    const char *srv_port_env = getenv("GRACE_SERVER_PORT");
    if (srv_port_env && srv_port_env[0]) {
        int64_t port = (int64_t)strtoll(srv_port_env, NULL, 10);
        if (port <= 0) port = 3000;
        const char *st_dir = getenv("GRACE_SERVER_STATIC");
        if (!st_dir || !st_dir[0]) st_dir = "public";
        return grace_nui_app_serve(app_p, port, st_dir);
    }
    char bundled_pub[1024];
    if (nui_detect_bundled_public_dir(bundled_pub, sizeof(bundled_pub))) {
        const char *port_env = getenv("PORT");
        int64_t port = (port_env && port_env[0]) ? (int64_t)strtoll(port_env, NULL, 10) : 3000;
        if (port <= 0) port = 3000;
        printf("serving Grace full-stack app on http://127.0.0.1:%lld/ (static: %s)\n", (long long)port, bundled_pub);
        fflush(stdout);
        return grace_nui_app_serve(app_p, port, bundled_pub);
    }
#endif
    app->running = 1;
    if (!app->plat_inited) {
        if (!nui_plat_app_init(app)) {
            app->headless_only = 1;
            for (int i = 0; i < app->win_len; i++) {
                if (app->windows[i]) {
                    app->windows[i]->headless = 1;
                    nui_win_prepare_frame(app->windows[i]);
                }
            }
            return 0;
        }
        app->plat_inited = 1;
    }
    for (int i = 0; i < app->timer_len; i++) {
        if (app->timers[i] && !app->timers[i]->cancelled && !app->timers[i]->plat_handle) {
            nui_plat_schedule_timer(app, app->timers[i]);
        }
    }
    return (int64_t)nui_plat_app_run(app);
}

int64_t grace_nui_app_run_frames(void *app_p, int64_t frames, int64_t dt_ms) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return 0;
    app->headless_only = 1;
    for (int i = 0; i < app->win_len; i++) {
        if (app->windows[i]) {
            app->windows[i]->headless = 1;
            nui_win_prepare_frame(app->windows[i]);
        }
    }
    int64_t step_ms = dt_ms > 0 ? dt_ms : 16;
    for (int64_t f = 0; f < frames; f++) {
        for (int ti = 0; ti < app->timer_len; ti++) {
            NuiTimer *t = app->timers[ti];
            if (!t || t->cancelled) continue;
            t->accum_ms += step_ms;
            if (t->accum_ms >= t->interval_ms) {
                t->accum_ms -= t->interval_ms;
                if (!t->repeating) t->cancelled = 1;
                nui_call_closure0(t->cb);
            }
        }
        for (int wi = 0; wi < app->win_len; wi++) {
            NuiWindow *w = app->windows[wi];
            if (w && !w->closed) {
                nui_win_prepare_frame(w);
                nui_win_tick_animations(w, (double)step_ms);
            }
        }
    }
    return frames;
}

void grace_nui_app_quit(void *app_p) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return;
    app->running = 0;
    if (!app->headless_only) nui_plat_app_quit(app);
}

/* ---------- Window ---------- */

void grace_nui_win_set_title(void *win_p, const char *title) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    nui_set_str(&win->title, title);
    if (!win->headless && win->plat_win) nui_plat_win_update_meta(win);
}

void grace_nui_win_set_description(void *win_p, const char *desc) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    nui_set_str(&win->description, desc);
#ifdef __wasm__
    if (!win->headless && win->plat_win) nui_web_set_meta("description", win->description ? win->description : "");
#endif
}

void grace_nui_win_set_status(void *win_p, int64_t code) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    win->http_status = (code >= 100 && code <= 599) ? code : 200;
}

void grace_nui_win_set_router(void *win_p, void *router_p) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    NuiRouter *r = (NuiRouter *)router_p;
    win->router = r;
    if (win->app && r) win->app->router = r;
    if (r) {
        r->attached_win = win;
        if (r->root_route) nui_router_sync_meta(r);
    }
}

static int64_t nui_router_mount_render_trampoline(void *env) {
    return (int64_t)(uintptr_t)grace_nui_router_render_view(env);
}

void grace_nui_win_mount_router(void *win_p, void *router_p) {
    NuiWindow *win = (NuiWindow *)win_p;
    NuiRouter *r = (NuiRouter *)router_p;
    if (!win || !r) return;
    grace_nui_win_set_router(win_p, router_p);
    /* Subscribe window to router updates */
    int found = 0;
    for (int i = 0; i < r->sub_len; i++) {
        if (r->subs[i].win == win) { found = 1; break; }
    }
    if (!found) {
        if (r->sub_len >= r->sub_cap) {
            r->sub_cap = r->sub_cap ? r->sub_cap * 2 : 4;
            r->subs = (NuiSignalSub *)realloc(r->subs, (size_t)r->sub_cap * sizeof(NuiSignalSub));
        }
        r->subs[r->sub_len].win = win;
        r->subs[r->sub_len].cb = NULL;
        r->subs[r->sub_len].is_str = 1;
        r->sub_len++;
    }
    r->mount_cl.fn = (void *)nui_router_mount_render_trampoline;
    r->mount_cl.env = r;
    win->render_cb = &r->mount_cl;
    win->dirty = 1;
    if (r->root_route) nui_router_sync_meta(r);
    if (!win->headless && win->plat_win) nui_plat_win_request_redraw(win);
}

void grace_nui_win_set_size(void *win_p, int64_t w, int64_t h) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    if (w > 0) win->width = w;
    if (h > 0) win->height = h;
    win->layout_dirty = 1;
    if (!win->headless && win->plat_win) nui_plat_win_update_meta(win);
    else if (win->root) nui_win_perform_layout(win);
}

void grace_nui_win_min_size(void *win_p, int64_t w, int64_t h) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    win->min_w = w; win->min_h = h;
    if (!win->headless && win->plat_win) nui_plat_win_update_meta(win);
}

void grace_nui_win_max_size(void *win_p, int64_t w, int64_t h) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    win->max_w = w; win->max_h = h;
    if (!win->headless && win->plat_win) nui_plat_win_update_meta(win);
}

void grace_nui_win_set_resizable(void *win_p, int64_t v) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    win->resizable = v ? 1 : 0;
    if (!win->headless && win->plat_win) nui_plat_win_update_meta(win);
}

void grace_nui_win_set_decorated(void *win_p, int64_t v) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    win->decorated = v ? 1 : 0;
    if (!win->headless && win->plat_win) nui_plat_win_update_meta(win);
}

void grace_nui_win_set_titlebar_style(void *win_p, const char *style) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || !style) return;
    if (strcmp(style, "unified") == 0) win->titlebar_style = 1;
    else if (strcmp(style, "hidden") == 0) win->titlebar_style = 2;
    else win->titlebar_style = 0;
    if (!win->headless && win->plat_win) nui_plat_win_update_meta(win);
}

int64_t grace_nui_win_width(void *win_p) { return win_p ? ((NuiWindow *)win_p)->width : 0; }
int64_t grace_nui_win_height(void *win_p) { return win_p ? ((NuiWindow *)win_p)->height : 0; }
int64_t grace_nui_win_scale(void *win_p) { return nui_f64_to_bits(win_p ? ((NuiWindow *)win_p)->scale : 1.0); }
int64_t grace_nui_win_is_dark(void *win_p) { return nui_win_effective_dark((NuiWindow *)win_p) ? 1 : 0; }

void grace_nui_win_set_theme(void *win_p, const char *mode) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || !mode) return;
    if (strcmp(mode, "dark") == 0) win->theme_override = 1;
    else if (strcmp(mode, "light") == 0) win->theme_override = 2;
    else win->theme_override = 0;
    nui_win_mark_dirty(win);
    if (win->root) nui_resolve_tree_styles(win, win->root, NULL);
}

void grace_nui_win_render(void *win_p, int64_t builder_cb) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    win->render_cb = (GraceClosure *)(uintptr_t)builder_cb;
    win->dirty = 1;
    if (!win->headless && win->plat_win) nui_plat_win_request_redraw(win);
}

void grace_nui_win_invalidate(void *win_p) {
    nui_win_mark_dirty((NuiWindow *)win_p);
}

void grace_nui_win_set_focus(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || !win->root) return;
    NuiElem *el = nui_find_by_id(win->root, id);
    if (win->focused_el && win->focused_el != el) {
        win->focused_el->focused = 0;
        nui_resolve_elem_style(win, win->focused_el, win->focused_el->parent ? &win->focused_el->parent->style : NULL);
    }
    win->focused_el = el;
    if (el) {
        el->focused = 1;
        nui_resolve_elem_style(win, el, el->parent ? &el->parent->style : NULL);
    }
    if (!win->headless) nui_plat_win_request_redraw(win);
}

void grace_nui_win_scroll_to(void *win_p, const char *id, int64_t x_bits, int64_t y_bits) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || !win->root) return;
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el) return;
    el->scroll_x = nui_clampd(nui_bits_to_f64(x_bits), 0.0, nui_fmaxd(0.0, el->content_w - el->w));
    el->scroll_y = nui_clampd(nui_bits_to_f64(y_bits), 0.0, nui_fmaxd(0.0, el->content_h - el->h));
    el->scroll_gen++;
    nui_win_perform_layout(win);
    if (!win->headless) nui_plat_win_request_redraw(win);
}

void grace_nui_win_webview_load_url(void *win_p, const char *id, const char *url) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el) return;
    nui_set_str(&el->url, url);
    nui_set_str(&el->last_loaded_url, url);
    if (!win->headless) nui_plat_webview_cmd(win, el, NUI_WV_LOAD_URL, url ? url : "", "");
}

void grace_nui_win_webview_load_html(void *win_p, const char *id, const char *html, const char *base) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el) return;
    nui_set_str(&el->html, html);
    nui_set_str(&el->last_loaded_html, html);
    if (!win->headless) nui_plat_webview_cmd(win, el, NUI_WV_LOAD_HTML, html ? html : "", base ? base : "");
}

void grace_nui_win_webview_eval_js(void *win_p, const char *id, const char *js) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el || win->headless) return;
    nui_plat_webview_cmd(win, el, NUI_WV_EVAL_JS, js ? js : "", "");
}

void grace_nui_win_webview_go_back(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || win->headless) return;
    NuiElem *el = nui_find_by_id(win->root, id);
    if (el) nui_plat_webview_cmd(win, el, NUI_WV_GO_BACK, "", "");
}

void grace_nui_win_webview_go_forward(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || win->headless) return;
    NuiElem *el = nui_find_by_id(win->root, id);
    if (el) nui_plat_webview_cmd(win, el, NUI_WV_GO_FORWARD, "", "");
}

void grace_nui_win_webview_reload(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || win->headless) return;
    NuiElem *el = nui_find_by_id(win->root, id);
    if (el) nui_plat_webview_cmd(win, el, NUI_WV_RELOAD, "", "");
}

char *grace_nui_win_open_file_dialog(void *win_p, const char *title, const char *filters) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || win->headless) return nui_strdup("");
    return nui_plat_file_dialog(win, 0, title ? title : "Open File", filters ? filters : "");
}

char *grace_nui_win_save_file_dialog(void *win_p, const char *title, const char *def_name) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || win->headless) return nui_strdup("");
    return nui_plat_file_dialog(win, 1, title ? title : "Save File", def_name ? def_name : "");
}

void grace_nui_win_on_key(void *win_p, int64_t cb_i64) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (win) win->on_key_cb = (GraceClosure *)(uintptr_t)cb_i64;
}

void grace_nui_win_on_close(void *win_p, int64_t cb_i64) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (win) win->on_close_cb = (GraceClosure *)(uintptr_t)cb_i64;
}

int64_t grace_nui_win_screenshot(void *win_p, const char *path) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || !path || !path[0] || win->headless) return 0;
    nui_win_prepare_frame(win);
    return nui_plat_win_screenshot(win, path) ? 1 : 0;
}

void grace_nui_win_close(void *win_p) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win || win->closed) return;
    win->closed = 1;
    if (!win->headless && win->plat_win) nui_plat_win_close(win);
}

void grace_nui_win_mount_headless(void *win_p) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    win->headless = 1;
    if (win->app) win->app->headless_only = 1;
    win->dirty = 1;
    nui_win_prepare_frame(win);
}

void grace_nui_win_step(void *win_p, int64_t dt_ms) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return;
    nui_win_prepare_frame(win);
    nui_win_tick_animations(win, (double)(dt_ms > 0 ? dt_ms : 16));
    if (win->dirty) nui_win_prepare_frame(win);
}

int64_t grace_nui_win_click_id(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return 0;
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el) return 0;
    double cx = el->abs_x + el->w * 0.5;
    double cy = el->abs_y + el->h * 0.5;
    nui_dispatch_pointer_down(win, cx, cy);
    return nui_dispatch_pointer_up(win, cx, cy) ? 1 : 0;
}

int64_t grace_nui_win_click_at(void *win_p, int64_t x_bits, int64_t y_bits) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return 0;
    double x = nui_bits_to_f64(x_bits), y = nui_bits_to_f64(y_bits);
    nui_dispatch_pointer_down(win, x, y);
    return nui_dispatch_pointer_up(win, x, y) ? 1 : 0;
}

void grace_nui_win_hover_at(void *win_p, int64_t x_bits, int64_t y_bits) {
    nui_dispatch_hover((NuiWindow *)win_p, nui_bits_to_f64(x_bits), nui_bits_to_f64(y_bits));
}

void grace_nui_win_scroll_at(void *win_p, int64_t x_bits, int64_t y_bits, int64_t dx_bits, int64_t dy_bits) {
    nui_dispatch_scroll((NuiWindow *)win_p, nui_bits_to_f64(x_bits), nui_bits_to_f64(y_bits),
                        nui_bits_to_f64(dx_bits), nui_bits_to_f64(dy_bits));
}

int64_t grace_nui_win_type_into(void *win_p, const char *id, const char *text) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return 0;
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el) return 0;
    nui_dispatch_input_change(win, el, text ? text : "");
    return 1;
}

int64_t grace_nui_win_submit_id(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return 0;
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el) return 0;
    nui_dispatch_input_submit(win, el);
    return 1;
}

int64_t grace_nui_win_send_webview_msg(void *win_p, const char *id, const char *msg) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return 0;
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el) return 0;
    nui_dispatch_webview_message(win, el, msg ? msg : "");
    return 1;
}

void grace_nui_win_press_key(void *win_p, const char *key, int64_t mods) {
    nui_dispatch_key((NuiWindow *)win_p, key ? key : "", key ? key : "", mods, 1);
}

int64_t grace_nui_win_box_x(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return nui_f64_to_bits(0.0);
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    return nui_f64_to_bits(el ? el->abs_x : 0.0);
}

int64_t grace_nui_win_box_y(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return nui_f64_to_bits(0.0);
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    return nui_f64_to_bits(el ? el->abs_y : 0.0);
}

int64_t grace_nui_win_box_w(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return nui_f64_to_bits(0.0);
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    return nui_f64_to_bits(el ? el->w : 0.0);
}

int64_t grace_nui_win_box_h(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return nui_f64_to_bits(0.0);
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    return nui_f64_to_bits(el ? el->h : 0.0);
}

char *grace_nui_win_node_text(void *win_p, const char *id) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return nui_strdup("");
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el) return nui_strdup("");
    if (el->kind == NUI_KIND_INPUT || el->kind == NUI_KIND_TEXTAREA) return nui_strdup(el->value);
    return el->source ? grace_ui_text(el->source) : nui_strdup(el->text);
}

char *grace_nui_win_node_prop(void *win_p, const char *id, const char *key) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return nui_strdup("");
    nui_win_prepare_frame(win);
    NuiElem *el = nui_find_by_id(win->root, id);
    if (!el || !el->source) return nui_strdup("");
    return grace_ui_prop(el->source, key);
}

int64_t grace_nui_win_node_count(void *win_p) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return 0;
    nui_win_prepare_frame(win);
    return nui_count_nodes(win->root);
}

int64_t grace_nui_win_render_count(void *win_p) {
    return win_p ? ((NuiWindow *)win_p)->render_count : 0;
}

int64_t grace_nui_win_active_animations(void *win_p) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return 0;
    return nui_count_active_anims(win->root);
}

char *grace_nui_win_layout_json(void *win_p) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return nui_strdup("null");
    nui_win_prepare_frame(win);
    GraceStrBuilder *sb = grace_sb_with_capacity(512);
    nui_write_layout_json(win->root, sb);
    return grace_html_into_str(sb);
}

/* ---------- Signals ---------- */

static void nui_sig_subscribe_active(NuiSignal *s) {
    if (!s || !g_nui_tracking_win) return;
    for (int i = 0; i < s->sub_len; i++) {
        if (s->subs[i].win == g_nui_tracking_win) return;
    }
    if (s->sub_len >= s->sub_cap) {
        s->sub_cap = s->sub_cap ? s->sub_cap * 2 : 4;
        s->subs = (NuiSignalSub *)realloc(s->subs, (size_t)s->sub_cap * sizeof(NuiSignalSub));
    }
    s->subs[s->sub_len].win = g_nui_tracking_win;
    s->subs[s->sub_len].cb = NULL;
    s->subs[s->sub_len].is_str = s->is_str;
    s->sub_len++;
}

static void nui_sig_notify(NuiSignal *s) {
    if (!s) return;
    for (int i = 0; i < s->sub_len; i++) {
        if (s->subs[i].win) nui_win_mark_dirty(s->subs[i].win);
        if (s->subs[i].cb) {
            if (s->is_str) nui_call_closure1(s->subs[i].cb, (int64_t)(uintptr_t)(s->s_val ? s->s_val : ""));
            else nui_call_closure1(s->subs[i].cb, s->i_val);
        }
    }
}

void *grace_nui_sig_new(int64_t init) {
    NuiSignal *s = (NuiSignal *)calloc(1, sizeof(NuiSignal));
    s->is_str = 0;
    s->i_val = init;
    return s;
}

int64_t grace_nui_sig_get(void *sp) {
    NuiSignal *s = (NuiSignal *)sp;
    if (!s) return 0;
    nui_sig_subscribe_active(s);
    return s->i_val;
}

int64_t grace_nui_sig_get_bool(void *sp) {
    return grace_nui_sig_get(sp) != 0 ? 1 : 0;
}

void grace_nui_sig_set(void *sp, int64_t val) {
    NuiSignal *s = (NuiSignal *)sp;
    if (!s || s->i_val == val) return;
    s->i_val = val;
    nui_sig_notify(s);
}

int64_t grace_nui_sig_add(void *sp, int64_t delta) {
    NuiSignal *s = (NuiSignal *)sp;
    if (!s) return 0;
    s->i_val += delta;
    if (delta != 0) nui_sig_notify(s);
    return s->i_val;
}

int64_t grace_nui_sig_toggle(void *sp) {
    NuiSignal *s = (NuiSignal *)sp;
    if (!s) return 0;
    s->i_val = s->i_val ? 0 : 1;
    nui_sig_notify(s);
    return s->i_val;
}

int64_t grace_nui_sig_peek(void *sp) {
    return sp ? ((NuiSignal *)sp)->i_val : 0;
}

void grace_nui_sig_on_change(void *sp, int64_t cb_i64) {
    NuiSignal *s = (NuiSignal *)sp;
    if (!s || !cb_i64) return;
    if (s->sub_len >= s->sub_cap) {
        s->sub_cap = s->sub_cap ? s->sub_cap * 2 : 4;
        s->subs = (NuiSignalSub *)realloc(s->subs, (size_t)s->sub_cap * sizeof(NuiSignalSub));
    }
    s->subs[s->sub_len].win = NULL;
    s->subs[s->sub_len].cb = (GraceClosure *)(uintptr_t)cb_i64;
    s->subs[s->sub_len].is_str = s->is_str;
    s->sub_len++;
}

void *grace_nui_strsig_new(const char *init) {
    NuiSignal *s = (NuiSignal *)calloc(1, sizeof(NuiSignal));
    s->is_str = 1;
    s->s_val = nui_strdup(init);
    return s;
}

char *grace_nui_strsig_get(void *sp) {
    NuiSignal *s = (NuiSignal *)sp;
    if (!s) return nui_strdup("");
    nui_sig_subscribe_active(s);
    return nui_strdup(s->s_val);
}

void grace_nui_strsig_set(void *sp, const char *val) {
    NuiSignal *s = (NuiSignal *)sp;
    if (!s) return;
    const char *v = val ? val : "";
    if (s->s_val && strcmp(s->s_val, v) == 0) return;
    free(s->s_val);
    s->s_val = nui_strdup(v);
    nui_sig_notify(s);
}

char *grace_nui_strsig_peek(void *sp) {
    NuiSignal *s = (NuiSignal *)sp;
    return nui_strdup(s ? s->s_val : "");
}

int64_t grace_nui_strsig_len(void *sp) {
    NuiSignal *s = (NuiSignal *)sp;
    if (!s) return 0;
    nui_sig_subscribe_active(s);
    return (int64_t)strlen(s->s_val ? s->s_val : "");
}

void grace_nui_strsig_on_change(void *sp, int64_t cb_i64) {
    grace_nui_sig_on_change(sp, cb_i64);
}

/* ---------- UiCanvas C ABI ---------- */

int64_t grace_nui_canvas_width(void *cp) { return nui_f64_to_bits(cp ? ((NuiCanvas *)cp)->width : 0.0); }
int64_t grace_nui_canvas_height(void *cp) { return nui_f64_to_bits(cp ? ((NuiCanvas *)cp)->height : 0.0); }

void grace_nui_canvas_clear(void *cp, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_CLEAR);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_fill_rect(void *cp, int64_t x, int64_t y, int64_t w, int64_t h, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_FILL_RECT);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
    cmd->c = nui_bits_to_f64(w); cmd->d = nui_bits_to_f64(h);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_stroke_rect(void *cp, int64_t x, int64_t y, int64_t w, int64_t h, int64_t lw, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_STROKE_RECT);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
    cmd->c = nui_bits_to_f64(w); cmd->d = nui_bits_to_f64(h);
    cmd->e = nui_bits_to_f64(lw);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_fill_rrect(void *cp, int64_t x, int64_t y, int64_t w, int64_t h, int64_t r, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_FILL_RRECT);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
    cmd->c = nui_bits_to_f64(w); cmd->d = nui_bits_to_f64(h);
    cmd->e = nui_bits_to_f64(r);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_stroke_rrect(void *cp, int64_t x, int64_t y, int64_t w, int64_t h, int64_t r, int64_t lw, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_STROKE_RRECT);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
    cmd->c = nui_bits_to_f64(w); cmd->d = nui_bits_to_f64(h);
    cmd->e = nui_bits_to_f64(r); cmd->f = nui_bits_to_f64(lw);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_fill_circle(void *cp, int64_t cx, int64_t cy, int64_t r, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_FILL_CIRCLE);
    cmd->a = nui_bits_to_f64(cx); cmd->b = nui_bits_to_f64(cy); cmd->c = nui_bits_to_f64(r);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_stroke_circle(void *cp, int64_t cx, int64_t cy, int64_t r, int64_t lw, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_STROKE_CIRCLE);
    cmd->a = nui_bits_to_f64(cx); cmd->b = nui_bits_to_f64(cy);
    cmd->c = nui_bits_to_f64(r); cmd->d = nui_bits_to_f64(lw);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_line(void *cp, int64_t x1, int64_t y1, int64_t x2, int64_t y2, int64_t lw, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_LINE);
    cmd->a = nui_bits_to_f64(x1); cmd->b = nui_bits_to_f64(y1);
    cmd->c = nui_bits_to_f64(x2); cmd->d = nui_bits_to_f64(y2);
    cmd->e = nui_bits_to_f64(lw);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_fill_grad_rect(void *cp, int64_t x, int64_t y, int64_t w, int64_t h, int64_t r, int64_t c1, int64_t c2, int64_t angle) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_FILL_GRAD_RECT);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
    cmd->c = nui_bits_to_f64(w); cmd->d = nui_bits_to_f64(h);
    cmd->e = nui_bits_to_f64(r); cmd->f = nui_bits_to_f64(angle);
    cmd->col1 = nui_color_unpack(c1);
    cmd->col2 = nui_color_unpack(c2);
}

void grace_nui_canvas_fill_text(void *cp, int64_t x, int64_t y, const char *text, int64_t fs, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_FILL_TEXT);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
    cmd->c = nui_bits_to_f64(fs);
    cmd->d = 0.0;
    cmd->text = nui_strdup(text);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_fill_text_mono(void *cp, int64_t x, int64_t y, const char *text, int64_t fs, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_FILL_TEXT);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
    cmd->c = nui_bits_to_f64(fs);
    cmd->d = 1.0;
    cmd->text = nui_strdup(text);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_fill_text_mono_right(void *cp, int64_t x, int64_t y, const char *text, int64_t fs, int64_t color) {
    NuiCanvas *cv = (NuiCanvas *)cp;
    if (!cv) return;
    NuiCanvasCmd *cmd = nui_canvas_push(cv, NUI_COP_FILL_TEXT);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
    cmd->c = nui_bits_to_f64(fs);
    cmd->d = 3.0;
    cmd->text = nui_strdup(text);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_begin_path(void *cp) { if (cp) nui_canvas_push((NuiCanvas *)cp, NUI_COP_BEGIN_PATH); }
void grace_nui_canvas_close_path(void *cp) { if (cp) nui_canvas_push((NuiCanvas *)cp, NUI_COP_CLOSE_PATH); }
void grace_nui_canvas_save(void *cp)       { if (cp) nui_canvas_push((NuiCanvas *)cp, NUI_COP_SAVE); }
void grace_nui_canvas_restore(void *cp)    { if (cp) nui_canvas_push((NuiCanvas *)cp, NUI_COP_RESTORE); }

void grace_nui_canvas_move_to(void *cp, int64_t x, int64_t y) {
    if (!cp) return;
    NuiCanvasCmd *cmd = nui_canvas_push((NuiCanvas *)cp, NUI_COP_MOVE_TO);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
}

void grace_nui_canvas_line_to(void *cp, int64_t x, int64_t y) {
    if (!cp) return;
    NuiCanvasCmd *cmd = nui_canvas_push((NuiCanvas *)cp, NUI_COP_LINE_TO);
    cmd->a = nui_bits_to_f64(x); cmd->b = nui_bits_to_f64(y);
}

void grace_nui_canvas_fill_path(void *cp, int64_t color) {
    if (!cp) return;
    NuiCanvasCmd *cmd = nui_canvas_push((NuiCanvas *)cp, NUI_COP_FILL_PATH);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_stroke_path(void *cp, int64_t lw, int64_t color) {
    if (!cp) return;
    NuiCanvasCmd *cmd = nui_canvas_push((NuiCanvas *)cp, NUI_COP_STROKE_PATH);
    cmd->a = nui_bits_to_f64(lw);
    cmd->col1 = nui_color_unpack(color);
}

void grace_nui_canvas_translate(void *cp, int64_t dx, int64_t dy) {
    if (!cp) return;
    NuiCanvasCmd *cmd = nui_canvas_push((NuiCanvas *)cp, NUI_COP_TRANSLATE);
    cmd->a = nui_bits_to_f64(dx); cmd->b = nui_bits_to_f64(dy);
}

void grace_nui_canvas_scale(void *cp, int64_t sx, int64_t sy) {
    if (!cp) return;
    NuiCanvasCmd *cmd = nui_canvas_push((NuiCanvas *)cp, NUI_COP_SCALE);
    cmd->a = nui_bits_to_f64(sx); cmd->b = nui_bits_to_f64(sy);
}

void grace_nui_canvas_rotate(void *cp, int64_t rad) {
    if (!cp) return;
    NuiCanvasCmd *cmd = nui_canvas_push((NuiCanvas *)cp, NUI_COP_ROTATE);
    cmd->a = nui_bits_to_f64(rad);
}

/* ---------- UiEvent C ABI ---------- */

char *grace_nui_ev_kind(void *ep)      { return nui_strdup(ep ? ((NuiEvent *)ep)->kind : ""); }
char *grace_nui_ev_target_id(void *ep) { return nui_strdup(ep ? ((NuiEvent *)ep)->target_id : ""); }
char *grace_nui_ev_key(void *ep)       { return nui_strdup(ep ? ((NuiEvent *)ep)->key : ""); }
char *grace_nui_ev_text(void *ep)      { return nui_strdup(ep && ((NuiEvent *)ep)->text ? ((NuiEvent *)ep)->text : ""); }
int64_t grace_nui_ev_x(void *ep)       { return nui_f64_to_bits(ep ? ((NuiEvent *)ep)->x : 0.0); }
int64_t grace_nui_ev_y(void *ep)       { return nui_f64_to_bits(ep ? ((NuiEvent *)ep)->y : 0.0); }
int64_t grace_nui_ev_dx(void *ep)      { return nui_f64_to_bits(ep ? ((NuiEvent *)ep)->dx : 0.0); }
int64_t grace_nui_ev_dy(void *ep)      { return nui_f64_to_bits(ep ? ((NuiEvent *)ep)->dy : 0.0); }
int64_t grace_nui_ev_mods(void *ep)    { return ep ? ((NuiEvent *)ep)->mods : 0; }
int64_t grace_nui_ev_ctrl(void *ep)    { return ep && (((NuiEvent *)ep)->mods & 2) ? 1 : 0; }
int64_t grace_nui_ev_shift(void *ep)   { return ep && (((NuiEvent *)ep)->mods & 1) ? 1 : 0; }
int64_t grace_nui_ev_alt(void *ep)     { return ep && (((NuiEvent *)ep)->mods & 4) ? 1 : 0; }
int64_t grace_nui_ev_meta(void *ep)    { return ep && (((NuiEvent *)ep)->mods & 8) ? 1 : 0; }


/* ==========================================================================
 * Reactive Cross-Platform Router (`Router`) & Server-Side Rendering / SSG
 * ========================================================================== */

static int nui_is_ssr_mode(void) {
    if (g_nui_ssr_active > 0) return 1;
    const char *env = getenv("GRACE_SSR_OUT");
    return (env && env[0]) ? 1 : 0;
}

static char *nui_url_decode(const char *s, size_t n, int plus_as_space) {
    char *out = (char *)malloc(n + 1);
    size_t o = 0;
    for (size_t i = 0; i < n; i++) {
        if (plus_as_space && s[i] == '+') {
            out[o++] = ' ';
        } else if (s[i] == '%' && i + 2 < n) {
            int hi = nui_hex_nibble(s[i + 1]);
            int lo = nui_hex_nibble(s[i + 2]);
            if (hi >= 0 && lo >= 0) {
                out[o++] = (char)((hi << 4) | lo);
                i += 2;
            } else {
                out[o++] = s[i];
            }
        } else {
            out[o++] = s[i];
        }
    }
    out[o] = '\0';
    return out;
}

static void nui_router_parse_url(const char *raw, char **out_full, char **out_path, char **out_query, char **out_hash) {
    if (!raw || !raw[0]) raw = "/";
    const char *hash_p = strchr(raw, '#');
    size_t before_hash = hash_p ? (size_t)(hash_p - raw) : strlen(raw);
    const char *q_p = NULL;
    for (size_t i = 0; i < before_hash; i++) {
        if (raw[i] == '?') { q_p = raw + i; break; }
    }
    size_t raw_path_len = q_p ? (size_t)(q_p - raw) : before_hash;

    /* Normalize path: ensure leading '/', collapse '//', strip trailing '/index.html' & trailing '/' */
    char *pbuf = (char *)malloc(raw_path_len + 2);
    size_t po = 0;
    if (raw_path_len == 0 || raw[0] != '/') pbuf[po++] = '/';
    for (size_t i = 0; i < raw_path_len; i++) {
        char c = raw[i];
        if (c == '/' && po > 0 && pbuf[po - 1] == '/') continue;
        pbuf[po++] = c;
    }
    pbuf[po] = '\0';

    if (po >= 11 && strcmp(pbuf + po - 11, "/index.html") == 0) {
        po -= 10; /* keep leading '/' */
        pbuf[po] = '\0';
    }
    while (po > 1 && pbuf[po - 1] == '/') {
        pbuf[--po] = '\0';
    }

    char *qstr = NULL;
    if (q_p) {
        size_t qlen = before_hash - (size_t)((q_p + 1) - raw);
        qstr = (char *)malloc(qlen + 1);
        memcpy(qstr, q_p + 1, qlen);
        qstr[qlen] = '\0';
    } else {
        qstr = nui_strdup("");
    }

    char *hstr = hash_p ? nui_strdup(hash_p + 1) : nui_strdup("");

    size_t flen = po + (qstr[0] ? 1 + strlen(qstr) : 0) + (hstr[0] ? 1 + strlen(hstr) : 0);
    char *full = (char *)malloc(flen + 1);
    size_t fo = 0;
    memcpy(full + fo, pbuf, po); fo += po;
    if (qstr[0]) { full[fo++] = '?'; size_t ql = strlen(qstr); memcpy(full + fo, qstr, ql); fo += ql; }
    if (hstr[0]) { full[fo++] = '#'; size_t hl = strlen(hstr); memcpy(full + fo, hstr, hl); fo += hl; }
    full[fo] = '\0';

    if (out_full) *out_full = full; else free(full);
    if (out_path) *out_path = pbuf; else free(pbuf);
    if (out_query) *out_query = qstr; else free(qstr);
    if (out_hash) *out_hash = hstr; else free(hstr);
}

static int nui_router_match_pattern(const char *pattern, const char *path, const char *want_param, char **out_val) {
    if (out_val) *out_val = NULL;
    if (!pattern || !path) return 0;

    char *np = NULL;
    nui_router_parse_url(pattern, NULL, &np, NULL, NULL);
    const char *p = np;
    const char *s = path;

    if (*p == '/') p++;
    if (*s == '/') s++;

    /* Root exact match */
    if (*p == '\0') {
        int ok = (*s == '\0');
        free(np);
        return ok;
    }

    while (*p) {
        const char *p_end = strchr(p, '/');
        size_t p_len = p_end ? (size_t)(p_end - p) : strlen(p);

        if (p_len > 0 && p[0] == '*') {
            if (*s == '\0') { free(np); return 0; }
            if (want_param && out_val) {
                const char *pname = (p_len > 1) ? (p + 1) : "*";
                size_t pnlen = (p_len > 1) ? (p_len - 1) : 1;
                if (strlen(want_param) == pnlen && memcmp(want_param, pname, pnlen) == 0) {
                    *out_val = nui_url_decode(s, strlen(s), 0);
                }
            }
            free(np);
            return 1;
        }

        if (*s == '\0') { free(np); return 0; }
        const char *s_end = strchr(s, '/');
        size_t s_len = s_end ? (size_t)(s_end - s) : strlen(s);
        if (s_len == 0) { free(np); return 0; }

        if (p_len > 1 && p[0] == ':') {
            if (want_param && out_val && strlen(want_param) == p_len - 1 && memcmp(want_param, p + 1, p_len - 1) == 0) {
                *out_val = nui_url_decode(s, s_len, 0);
            }
        } else {
            if (p_len != s_len || memcmp(p, s, p_len) != 0) {
                free(np);
                return 0;
            }
        }

        p = p_end ? (p_end + 1) : (p + p_len);
        s = s_end ? (s_end + 1) : (s + s_len);
    }

    int ok = (*s == '\0');
    free(np);
    return ok;
}

static char *nui_router_query_param(const char *query, const char *key) {
    if (!query || !query[0] || !key || !key[0]) return nui_strdup("");
    const char *p = query;
    while (*p) {
        const char *amp = strchr(p, '&');
        size_t pair_len = amp ? (size_t)(amp - p) : strlen(p);
        const char *eq = NULL;
        for (size_t i = 0; i < pair_len; i++) {
            if (p[i] == '=') { eq = p + i; break; }
        }
        size_t klen = eq ? (size_t)(eq - p) : pair_len;
        char *dk = nui_url_decode(p, klen, 1);
        int match = (strcmp(dk, key) == 0);
        free(dk);
        if (match) {
            if (!eq) return nui_strdup("");
            size_t vlen = pair_len - klen - 1;
            return nui_url_decode(eq + 1, vlen, 1);
        }
        if (!amp) break;
        p = amp + 1;
    }
    return nui_strdup("");
}

static void nui_router_subscribe_active(NuiRouter *r) {
    if (!r || !g_nui_tracking_win) return;
    for (int i = 0; i < r->sub_len; i++) {
        if (r->subs[i].win == g_nui_tracking_win) return;
    }
    if (r->sub_len >= r->sub_cap) {
        r->sub_cap = r->sub_cap ? r->sub_cap * 2 : 4;
        r->subs = (NuiSignalSub *)realloc(r->subs, (size_t)r->sub_cap * sizeof(NuiSignalSub));
    }
    r->subs[r->sub_len].win = g_nui_tracking_win;
    r->subs[r->sub_len].cb = NULL;
    r->subs[r->sub_len].is_str = 1;
    r->sub_len++;
}

static void nui_router_notify(NuiRouter *r) {
    if (!r) return;
    for (int i = 0; i < r->sub_len; i++) {
        if (r->subs[i].win) nui_win_mark_dirty(r->subs[i].win);
        if (r->subs[i].cb) {
            nui_call_closure1(r->subs[i].cb, (int64_t)(uintptr_t)(r->path ? r->path : "/"));
        }
    }
}

static NuiElem *nui_find_primary_scroll(NuiElem *el) {
    if (!el) return NULL;
    NuiElem *first_scroll = NULL;
    if (el->kind == NUI_KIND_SCROLL) {
        if (el->content_h > el->h + 1.0 || el->content_w > el->w + 1.0) return el;
        first_scroll = el;
    }
    for (int i = 0; i < el->child_len; i++) {
        NuiElem *f = nui_find_primary_scroll(el->children[i]);
        if (f) {
            if (f->content_h > f->h + 1.0 || f->content_w > f->w + 1.0) return f;
            if (!first_scroll) first_scroll = f;
        }
    }
    return first_scroll;
}

static void nui_router_save_scroll(NuiRouter *r) {
    if (!r || r->hist_idx < 0 || r->hist_idx >= r->hist_len) return;
    NuiWindow *win = r->attached_win;
    if (!win && g_nui_active_app && g_nui_active_app->win_len > 0) win = g_nui_active_app->windows[0];
    if (!win || !win->root) return;
    NuiElem *sc = nui_find_primary_scroll(win->root);
    if (sc) {
        r->hist_sx[r->hist_idx] = sc->scroll_x;
        r->hist_sy[r->hist_idx] = sc->scroll_y;
    }
}

static int nui_route_match_effective_pres(const NuiRouteMatch *m) {
    if (!m || m->depth <= 0) return NUI_PRES_PUSH;
    for (int i = m->depth - 1; i >= 0; i--) {
        if (m->chain[i] && m->chain[i]->presentation != NUI_PRES_PUSH) {
            return m->chain[i]->presentation;
        }
    }
    return NUI_PRES_PUSH;
}

static int nui_pres_is_modal(int pres) {
    return pres == NUI_PRES_MODAL || pres == NUI_PRES_SHEET;
}

/* mode: 0 = popstate/SSR/internal, 1 = push, 2 = replace, 3 = history back/forward */
static void nui_router_apply(NuiRouter *r, const char *raw_url, int mode) {
    if (!r) return;
    char *nf = NULL, *np = NULL, *nq = NULL, *nh = NULL;
    nui_router_parse_url(raw_url, &nf, &np, &nq, &nh);

    if (mode == 1 && r->full_url && strcmp(r->full_url, nf) == 0) {
        free(nf); free(np); free(nq); free(nh);
        return;
    }

    if (mode == 1 || mode == 2) {
        nui_router_save_scroll(r);
    }

    char *prev_full = nui_strdup(r->full_url ? r->full_url : "/");
    int prev_was_modal = nui_pres_is_modal(nui_route_match_effective_pres(&r->cur_match));

    /* Check if target route requests `replace` presentation on a push */
    int eff_mode = mode;

    free(r->full_url); r->full_url = nf;
    free(r->path);     r->path = np;
    free(r->query);    r->query = nq;
    free(r->hash);     r->hash = nh;
    r->nav_gen++;

    if (r->root_route) {
        nui_router_sync_route_tree(r, 1, eff_mode, prev_full, prev_was_modal);
        if (eff_mode == 1 && nui_route_match_effective_pres(&r->cur_match) == NUI_PRES_REPLACE) {
            eff_mode = 2;
        }
    }

    if (eff_mode == 1) {
        /* Truncate any forward history entries after hist_idx */
        for (int i = r->hist_idx + 1; i < r->hist_len; i++) free(r->history[i]);
        r->hist_len = r->hist_idx + 1;
        if (r->hist_len >= r->hist_cap) {
            r->hist_cap = r->hist_cap ? r->hist_cap * 2 : 16;
            r->history = (char **)realloc(r->history, (size_t)r->hist_cap * sizeof(char *));
            r->hist_sx = (double *)realloc(r->hist_sx, (size_t)r->hist_cap * sizeof(double));
            r->hist_sy = (double *)realloc(r->hist_sy, (size_t)r->hist_cap * sizeof(double));
        }
        r->history[r->hist_len] = nui_strdup(r->full_url);
        r->hist_sx[r->hist_len] = 0.0;
        r->hist_sy[r->hist_len] = 0.0;
        r->hist_len++;
        r->hist_idx = r->hist_len - 1;
        if (!nui_pres_is_modal(nui_route_match_effective_pres(&r->cur_match))) {
            r->pending_scroll_restore = 1;
            r->pending_scroll_x = 0.0;
            r->pending_scroll_y = 0.0;
        }
#ifdef __wasm__
        nui_web_history_push(r->full_url);
#endif
    } else if (eff_mode == 2) {
        if (r->hist_len > 0 && r->hist_idx >= 0 && r->hist_idx < r->hist_len) {
            free(r->history[r->hist_idx]);
            r->history[r->hist_idx] = nui_strdup(r->full_url);
        }
#ifdef __wasm__
        nui_web_history_replace(r->full_url);
#endif
    } else if (eff_mode == 3) {
        if (r->hist_idx >= 0 && r->hist_idx < r->hist_len) {
            r->pending_scroll_restore = 1;
            r->pending_scroll_x = r->hist_sx[r->hist_idx];
            r->pending_scroll_y = r->hist_sy[r->hist_idx];
        }
    }

    free(prev_full);
    nui_router_notify(r);
}

void *grace_nui_router_new(const char *initial_path) {
    NuiRouter *r = (NuiRouter *)calloc(1, sizeof(NuiRouter));
    char *init = NULL;
#ifdef __wasm__
    init = nui_web_get_location();
    if (!init || !init[0]) {
        free(init);
        init = nui_strdup(initial_path && initial_path[0] ? initial_path : "/");
    }
#else
    const char *env_p = getenv("GRACE_SSR_PATH");
    if (env_p && env_p[0]) {
        init = nui_strdup(env_p);
    } else {
        init = nui_strdup(initial_path && initial_path[0] ? initial_path : "/");
    }
#endif
    nui_router_parse_url(init, &r->full_url, &r->path, &r->query, &r->hash);
    free(init);

    r->hist_cap = 16;
    r->history = (char **)malloc((size_t)r->hist_cap * sizeof(char *));
    r->hist_sx = (double *)calloc((size_t)r->hist_cap, sizeof(double));
    r->hist_sy = (double *)calloc((size_t)r->hist_cap, sizeof(double));
    r->history[0] = nui_strdup(r->full_url);
    r->hist_len = 1;
    r->hist_idx = 0;
    r->preload_mode = 1;

    g_nui_active_router = r;
    if (g_nui_active_app && !g_nui_active_app->router) {
        g_nui_active_app->router = r;
    }
    return r;
}

char *grace_nui_router_path(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return nui_strdup("/");
    nui_router_subscribe_active(r);
    return nui_strdup(r->path ? r->path : "/");
}

char *grace_nui_router_peek_path(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    return nui_strdup(r && r->path ? r->path : "/");
}

char *grace_nui_router_full_path(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return nui_strdup("/");
    nui_router_subscribe_active(r);
    return nui_strdup(r->full_url ? r->full_url : "/");
}

char *grace_nui_router_query_raw(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return nui_strdup("");
    nui_router_subscribe_active(r);
    return nui_strdup(r->query ? r->query : "");
}

char *grace_nui_router_query(void *rp, const char *key) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return nui_strdup("");
    nui_router_subscribe_active(r);
    return nui_router_query_param(r->query, key);
}

char *grace_nui_router_hash(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return nui_strdup("");
    nui_router_subscribe_active(r);
    return nui_strdup(r->hash ? r->hash : "");
}

void grace_nui_router_push(void *rp, const char *url) {
    nui_router_apply((NuiRouter *)rp, url, 1);
}

void grace_nui_router_replace(void *rp, const char *url) {
    nui_router_apply((NuiRouter *)rp, url, 2);
}

void grace_nui_router_back(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return;
    nui_router_save_scroll(r);
#ifdef __wasm__
    if (r->hist_idx > 0) {
        r->hist_idx--;
        r->pending_scroll_restore = 1;
        r->pending_scroll_x = r->hist_sx[r->hist_idx];
        r->pending_scroll_y = r->hist_sy[r->hist_idx];
    }
    nui_web_history_go(-1);
#else
    if (r->hist_idx <= 0) return;
    r->hist_idx--;
    nui_router_apply(r, r->history[r->hist_idx], 3);
#endif
}

void grace_nui_router_forward(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return;
    nui_router_save_scroll(r);
#ifdef __wasm__
    if (r->hist_idx + 1 < r->hist_len) {
        r->hist_idx++;
        r->pending_scroll_restore = 1;
        r->pending_scroll_x = r->hist_sx[r->hist_idx];
        r->pending_scroll_y = r->hist_sy[r->hist_idx];
    }
    nui_web_history_go(1);
#else
    if (r->hist_idx + 1 >= r->hist_len) return;
    r->hist_idx++;
    nui_router_apply(r, r->history[r->hist_idx], 3);
#endif
}

int64_t grace_nui_router_can_back(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return 0;
    nui_router_subscribe_active(r);
    return r->hist_idx > 0 ? 1 : 0;
}

int64_t grace_nui_router_can_forward(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return 0;
    nui_router_subscribe_active(r);
    return (r->hist_idx + 1 < r->hist_len) ? 1 : 0;
}

int64_t grace_nui_router_matches(void *rp, const char *pattern) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return 0;
    nui_router_subscribe_active(r);
    return nui_router_match_pattern(pattern, r->path ? r->path : "/", NULL, NULL) ? 1 : 0;
}

char *grace_nui_router_param(void *rp, const char *pattern, const char *name) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r || !name || !name[0]) return nui_strdup("");
    nui_router_subscribe_active(r);
    char *val = NULL;
    if (nui_router_match_pattern(pattern, r->path ? r->path : "/", name, &val) && val) {
        return val;
    }
    free(val);
    return nui_strdup("");
}

void grace_nui_router_route(void *rp, const char *path) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return;
    char *np = NULL;
    nui_router_parse_url(path, NULL, &np, NULL, NULL);
    for (int i = 0; i < r->route_len; i++) {
        if (strcmp(r->routes[i], np) == 0) { free(np); return; }
    }
    if (r->route_len >= r->route_cap) {
        r->route_cap = r->route_cap ? r->route_cap * 2 : 16;
        r->routes = (char **)realloc(r->routes, (size_t)r->route_cap * sizeof(char *));
    }
    r->routes[r->route_len++] = np;
}

int64_t grace_nui_router_route_count(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return 0;
    if (r->root_route && !r->ssg_collected) nui_router_collect_ssg_routes(r);
    return (int64_t)r->route_len;
}

char *grace_nui_router_route_at(void *rp, int64_t idx) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return nui_strdup("");
    if (r->root_route && !r->ssg_collected) nui_router_collect_ssg_routes(r);
    if (idx < 0 || idx >= r->route_len) return nui_strdup("");
    return nui_strdup(r->routes[idx]);
}

void grace_nui_router_on_change(void *rp, int64_t cb_i64) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r || !cb_i64) return;
    if (r->sub_len >= r->sub_cap) {
        r->sub_cap = r->sub_cap ? r->sub_cap * 2 : 4;
        r->subs = (NuiSignalSub *)realloc(r->subs, (size_t)r->sub_cap * sizeof(NuiSignalSub));
    }
    r->subs[r->sub_len].win = NULL;
    r->subs[r->sub_len].cb = (GraceClosure *)(uintptr_t)cb_i64;
    r->subs[r->sub_len].is_str = 1;
    r->sub_len++;
}

/* ==========================================================================
 * Declarative Universal Route Tree Engine (TanStack Router + iOS/Android)
 * ========================================================================== */

static int64_t nui_now_ms(void) {
    int64_t ms = grace_time_now_ns() / 1000000LL;
    return ms > 0 ? ms : 1;
}

static void nui_route_match_clear(NuiRouteMatch *m) {
    if (!m) return;
    for (int i = 0; i < m->param_len; i++) {
        free(m->params[i].key);
        free(m->params[i].val);
    }
    memset(m, 0, sizeof(*m));
}

static void nui_route_match_copy(NuiRouteMatch *dst, const NuiRouteMatch *src) {
    nui_route_match_clear(dst);
    if (!src) return;
    dst->depth = src->depth;
    dst->matched = src->matched;
    for (int i = 0; i < src->depth && i < NUI_ROUTE_MAX_DEPTH; i++) {
        dst->chain[i] = src->chain[i];
    }
    dst->param_len = src->param_len;
    for (int i = 0; i < src->param_len && i < NUI_ROUTE_MAX_PARAMS; i++) {
        dst->params[i].key = nui_strdup(src->params[i].key);
        dst->params[i].val = nui_strdup(src->params[i].val);
    }
}

static void nui_route_match_trim_params(NuiRouteMatch *m, int target_len) {
    while (m->param_len > target_len) {
        m->param_len--;
        free(m->params[m->param_len].key);
        free(m->params[m->param_len].val);
        m->params[m->param_len].key = NULL;
        m->params[m->param_len].val = NULL;
    }
}

static void nui_route_match_add_param(NuiRouteMatch *m, const char *key, const char *val) {
    if (!m || !key || !key[0]) return;
    for (int i = 0; i < m->param_len; i++) {
        if (strcmp(m->params[i].key, key) == 0) {
            nui_set_str(&m->params[i].val, val ? val : "");
            return;
        }
    }
    if (m->param_len < NUI_ROUTE_MAX_PARAMS) {
        m->params[m->param_len].key = nui_strdup(key);
        m->params[m->param_len].val = nui_strdup(val ? val : "");
        m->param_len++;
    }
}

static int nui_split_path_segs(const char *path, char **out_segs, int max_segs) {
    if (!path || !path[0]) return 0;
    int n = 0;
    const char *p = path;
    while (*p && n < max_segs) {
        while (*p == '/') p++;
        if (!*p) break;
        const char *e = strchr(p, '/');
        size_t len = e ? (size_t)(e - p) : strlen(p);
        char *seg = (char *)malloc(len + 1);
        memcpy(seg, p, len);
        seg[len] = '\0';
        out_segs[n++] = seg;
        p = e ? e + 1 : p + len;
    }
    return n;
}

static void nui_free_path_segs(char **segs, int n) {
    for (int i = 0; i < n; i++) free(segs[i]);
}

static int nui_route_child_priority(NuiRoute *ch) {
    if (!ch) return 5;
    if (ch->kind == NUI_RK_INDEX) return 0;
    const char *p = ch->path ? ch->path : "";
    while (*p == '/') p++;
    if (!*p) return 2; /* pathless container (layout / tabs / stack) */
    if (*p == ':') return 3;
    if (*p == '*') return 4;
    return 1; /* static segment */
}

static int nui_route_match_rec(
    NuiRoute *node,
    char **url_segs, int url_seg_len, int seg_pos,
    NuiRouteMatch *cur, int depth,
    NuiRouteMatch *best_partial
) {
    if (!node || depth >= NUI_ROUTE_MAX_DEPTH) return 0;
    int saved_params = cur->param_len;
    int next_pos = seg_pos;

    if (node->kind == NUI_RK_INDEX) {
        if (seg_pos != url_seg_len) return 0;
    } else {
        char *psegs[64];
        int plen = nui_split_path_segs(node->path, psegs, 64);
        int ok = 1;
        for (int i = 0; i < plen; i++) {
            const char *ps = psegs[i];
            if (ps[0] == '*') {
                if (next_pos >= url_seg_len) { ok = 0; break; }
                GraceStrBuilder *sb = grace_sb_with_capacity(64);
                for (int k = next_pos; k < url_seg_len; k++) {
                    if (k > next_pos) grace_sb_push_byte(sb, '/');
                    char *dec = nui_url_decode(url_segs[k], strlen(url_segs[k]), 0);
                    grace_sb_push_str(sb, dec);
                    free(dec);
                }
                char *joined = grace_sb_finish(sb);
                grace_sb_free(sb);
                const char *pname = (ps[1] != '\0') ? (ps + 1) : "*";
                nui_route_match_add_param(cur, pname, joined);
                free(joined);
                next_pos = url_seg_len;
                break;
            }
            if (next_pos >= url_seg_len) { ok = 0; break; }
            if (ps[0] == ':' && ps[1] != '\0') {
                char *dec = nui_url_decode(url_segs[next_pos], strlen(url_segs[next_pos]), 0);
                nui_route_match_add_param(cur, ps + 1, dec);
                free(dec);
                next_pos++;
            } else {
                if (strcmp(ps, url_segs[next_pos]) != 0) { ok = 0; break; }
                next_pos++;
            }
        }
        nui_free_path_segs(psegs, plen);
        if (!ok) {
            nui_route_match_trim_params(cur, saved_params);
            return 0;
        }
    }

    cur->chain[depth] = node;
    cur->depth = depth + 1;

    /* Record deepest matched container layout for 404 fallback */
    if (best_partial && (node->kind == NUI_RK_LAYOUT || node->kind == NUI_RK_TABS || node->kind == NUI_RK_STACK || node->not_found_cb)) {
        if (cur->depth > best_partial->depth || (cur->depth == best_partial->depth && node->not_found_cb)) {
            nui_route_match_copy(best_partial, cur);
            best_partial->matched = 0;
        }
    }

    if (node->child_len == 0) {
        if (next_pos == url_seg_len) {
            cur->matched = 1;
            return 1;
        }
        nui_route_match_trim_params(cur, saved_params);
        cur->depth = depth;
        return 0;
    }

    /* 5-pass specificity: 0=index, 1=static, 2=pathless container, 3=:param, 4=*wildcard */
    for (int pass = 0; pass <= 4; pass++) {
        for (int i = 0; i < node->child_len; i++) {
            NuiRoute *ch = node->children[i];
            if (nui_route_child_priority(ch) != pass) continue;
            int sp = cur->param_len;
            if (nui_route_match_rec(ch, url_segs, url_seg_len, next_pos, cur, depth + 1, best_partial)) {
                return 1;
            }
            nui_route_match_trim_params(cur, sp);
            cur->depth = depth + 1;
        }
    }

    /* If a non-layout screen with children matches exact URL itself and has a view, allow matching it */
    if (node->kind == NUI_RK_SCREEN && next_pos == url_seg_len && node->view_cb) {
        cur->matched = 1;
        return 1;
    }

    nui_route_match_trim_params(cur, saved_params);
    cur->depth = depth;
    return 0;
}

static void nui_route_match_tree(NuiRoute *root, const char *path, NuiRouteMatch *out) {
    nui_route_match_clear(out);
    if (!root) return;
    char *url_segs[64];
    int url_len = nui_split_path_segs(path ? path : "/", url_segs, 64);

    NuiRouteMatch cur;
    NuiRouteMatch partial;
    memset(&cur, 0, sizeof(cur));
    memset(&partial, 0, sizeof(partial));

    if (nui_route_match_rec(root, url_segs, url_len, 0, &cur, 0, &partial)) {
        nui_route_match_copy(out, &cur);
    } else if (partial.depth > 0) {
        nui_route_match_copy(out, &partial);
        out->matched = 0;
    } else {
        out->chain[0] = root;
        out->depth = 1;
        out->matched = 0;
    }

    nui_route_match_clear(&cur);
    nui_route_match_clear(&partial);
    nui_free_path_segs(url_segs, url_len);
}

/* Build deterministic pointer-free tree key (identical on native SSR server & WASM client) */
static char *nui_route_tree_key(NuiRoute *rt) {
    if (!rt) return nui_strdup("r");
    if (rt->id && rt->id[0]) return nui_strdup(rt->id);
    int idxs[NUI_ROUTE_MAX_DEPTH];
    int n = 0;
    NuiRoute *cur = rt;
    while (cur && cur->parent && n < NUI_ROUTE_MAX_DEPTH) {
        NuiRoute *p = cur->parent;
        int found = 0;
        for (int i = 0; i < p->child_len; i++) {
            if (p->children[i] == cur) { found = i; break; }
        }
        idxs[n++] = found;
        cur = p;
    }
    GraceStrBuilder *sb = grace_sb_with_capacity(32);
    grace_sb_push_byte(sb, 'r');
    for (int i = n - 1; i >= 0; i--) {
        char buf[24];
        snprintf(buf, sizeof(buf), ".%d", idxs[i]);
        grace_sb_push_str(sb, buf);
    }
    char *res = grace_sb_finish(sb);
    grace_sb_free(sb);
    return res;
}

static char *nui_route_make_cache_key(NuiRoute *rt, const char *path, const char *query) {
    char *tk = nui_route_tree_key(rt);
    const char *p = (path && path[0]) ? path : "/";
    const char *q = query ? query : "";
    size_t len = strlen(tk) + 1 + strlen(p) + (q[0] ? 1 + strlen(q) : 0) + 1;
    char *out = (char *)malloc(len);
    if (q[0]) snprintf(out, len, "%s|%s?%s", tk, p, q);
    else snprintf(out, len, "%s|%s", tk, p);
    free(tk);
    return out;
}

static char *nui_route_full_static_path(NuiRoute *rt) {
    if (!rt) return nui_strdup("/");
    NuiRoute *anc[NUI_ROUTE_MAX_DEPTH];
    int n = 0;
    for (NuiRoute *c = rt; c && n < NUI_ROUTE_MAX_DEPTH; c = c->parent) anc[n++] = c;
    GraceStrBuilder *sb = grace_sb_with_capacity(64);
    for (int i = n - 1; i >= 0; i--) {
        if (anc[i]->kind == NUI_RK_INDEX) continue;
        char *segs[32];
        int sn = nui_split_path_segs(anc[i]->path, segs, 32);
        for (int j = 0; j < sn; j++) {
            grace_sb_push_byte(sb, '/');
            grace_sb_push_str(sb, segs[j]);
        }
        nui_free_path_segs(segs, sn);
    }
    if (sb->len == 0) grace_sb_push_byte(sb, '/');
    char *res = grace_sb_finish(sb);
    grace_sb_free(sb);
    return res;
}

static NuiLoaderEntry *nui_router_find_loader(NuiRouter *r, NuiRoute *rt, const char *cache_key, int create) {
    if (!r || !cache_key) return NULL;
    for (int i = 0; i < r->loader_len; i++) {
        if (r->loaders[i].route == rt && r->loaders[i].cache_key && strcmp(r->loaders[i].cache_key, cache_key) == 0) {
            return &r->loaders[i];
        }
    }
    if (!create) return NULL;
    if (r->loader_len >= r->loader_cap) {
        r->loader_cap = r->loader_cap ? r->loader_cap * 2 : 16;
        r->loaders = (NuiLoaderEntry *)realloc(r->loaders, (size_t)r->loader_cap * sizeof(NuiLoaderEntry));
    }
    NuiLoaderEntry *e = &r->loaders[r->loader_len++];
    memset(e, 0, sizeof(*e));
    e->route = rt;
    e->cache_key = nui_strdup(cache_key);
    e->data = nui_strdup("");
    e->error = nui_strdup("");
    return e;
}

static void nui_router_clear_loader_cache(NuiRouter *r) {
    if (!r) return;
    for (int i = 0; i < r->loader_len; i++) {
        free(r->loaders[i].cache_key);
        free(r->loaders[i].data);
        free(r->loaders[i].error);
    }
    r->loader_len = 0;
}

static NuiRouteCtx *nui_rctx_alloc(
    NuiRouter *r, NuiRoute *rt, int level, NuiRouteMatch *m,
    const char *path, const char *full_path, const char *query, const char *hash,
    int is_loader, int is_preload, int is_bg
) {
    NuiRouteCtx *ctx = (NuiRouteCtx *)calloc(1, sizeof(NuiRouteCtx));
    ctx->router = r;
    ctx->route = rt;
    ctx->level = level;
    ctx->match = m;
    ctx->is_bg_render = is_bg;
    ctx->path = nui_strdup(path ? path : "/");
    ctx->full_path = nui_strdup(full_path ? full_path : "/");
    ctx->query = nui_strdup(query ? query : "");
    ctx->hash = nui_strdup(hash ? hash : "");
    if (m) {
        ctx->param_len = m->param_len;
        for (int i = 0; i < m->param_len && i < NUI_ROUTE_MAX_PARAMS; i++) {
            ctx->params[i].key = nui_strdup(m->params[i].key);
            ctx->params[i].val = nui_strdup(m->params[i].val);
        }
    }
    ctx->cache_key = nui_route_make_cache_key(rt, ctx->path, ctx->query);
    ctx->load_gen = r ? r->load_gen : 0;
    ctx->is_loader_ctx = is_loader;
    ctx->is_preload = is_preload;

    if (r) {
        if (r->live_ctx_len >= r->live_ctx_cap) {
            r->live_ctx_cap = r->live_ctx_cap ? r->live_ctx_cap * 2 : 32;
            r->live_ctxs = (NuiRouteCtx **)realloc(r->live_ctxs, (size_t)r->live_ctx_cap * sizeof(NuiRouteCtx *));
        }
        r->live_ctxs[r->live_ctx_len++] = ctx;
    }
    return ctx;
}

static NuiRoute *nui_find_enclosing_tabs(NuiRoute *rt) {
    for (NuiRoute *c = rt; c; c = c->parent) {
        if (c->kind == NUI_RK_TABS) return c;
    }
    return NULL;
}

static NuiRoute *nui_find_any_tabs(NuiRoute *rt) {
    if (!rt) return NULL;
    if (rt->kind == NUI_RK_TABS) return rt;
    for (int i = 0; i < rt->child_len; i++) {
        NuiRoute *f = nui_find_any_tabs(rt->children[i]);
        if (f) return f;
    }
    return NULL;
}

static NuiTabState *nui_router_tab_state(NuiRouter *r, NuiRoute *tab_child, int create) {
    if (!r || !tab_child) return NULL;
    for (int i = 0; i < r->tab_state_len; i++) {
        if (r->tab_states[i].tab_route == tab_child) return &r->tab_states[i];
    }
    if (!create) return NULL;
    if (r->tab_state_len >= r->tab_state_cap) {
        r->tab_state_cap = r->tab_state_cap ? r->tab_state_cap * 2 : 8;
        r->tab_states = (NuiTabState *)realloc(r->tab_states, (size_t)r->tab_state_cap * sizeof(NuiTabState));
    }
    NuiTabState *ts = &r->tab_states[r->tab_state_len++];
    memset(ts, 0, sizeof(*ts));
    ts->tab_route = tab_child;
    ts->tab_id = nui_strdup(tab_child->tab_id ? tab_child->tab_id : "");
    return ts;
}

static void nui_router_run_match_loaders(
    NuiRouter *r, NuiRouteMatch *m,
    const char *path, const char *full_path, const char *query, const char *hash,
    int is_preload, int force_refresh
) {
    if (!r || !m || !m->matched) return;
    int64_t now = nui_now_ms();
    NuiApp *app = (r->attached_win && r->attached_win->app) ? r->attached_win->app : g_nui_active_app;
    int ssr = nui_is_ssr_mode();

    for (int i = 0; i < m->depth; i++) {
        NuiRoute *rt = m->chain[i];
        if (!rt || !rt->loader_cb) continue;
        char *ck = nui_route_make_cache_key(rt, path, query);
        NuiLoaderEntry *le = nui_router_find_loader(r, rt, ck, 1);

        /* Automatic SSR `#__grace-state` hydration on client boot (zero double-fetch!) */
        if (!ssr && !force_refresh && !le->hydrated_once) {
            size_t sk_len = strlen(ck) + 5;
            char *sk = (char *)malloc(sk_len);
            snprintf(sk, sk_len, "__r:%s", ck);
            if (grace_nui_app_has_ssr_data(app, sk)) {
                char *hd = grace_nui_app_get_ssr_data(app, sk);
                nui_set_str(&le->data, hd ? hd : "");
                nui_set_str(&le->error, "");
                free(hd);
                le->state = 2;
                le->hydrated_once = 1;
                le->updated_ms = now;
                le->load_gen = r->load_gen;
                free(sk);
                free(ck);
                continue;
            }
            free(sk);
        }

        /* SWR cache freshness check */
        if (!ssr && !force_refresh && le->state == 2 && le->updated_ms > 0) {
            if (rt->stale_ms > 0 && (now - le->updated_ms) < rt->stale_ms) {
                free(ck);
                continue;
            }
        }
        /* Don't duplicate an already in-flight preload/load for the exact same key */
        if (!ssr && !force_refresh && le->state == 1 && le->load_gen == r->load_gen) {
            free(ck);
            continue;
        }
        if (is_preload && le->state == 1) {
            free(ck);
            continue;
        }

        le->load_gen = r->load_gen;
        if (le->state != 2) le->state = 1; /* pending (keep stale data visible if state==2) */
        else if (!ssr) le->state = 1;      /* mark pending during SWR revalidate; render keeps stale data if non-empty */

        NuiRouteCtx *lctx = nui_rctx_alloc(r, rt, i, m, path, full_path, query, hash, 1, is_preload, 0);
        nui_call_closure1(rt->loader_cb, (int64_t)(uintptr_t)lctx);
        lctx->match = NULL; /* detach stack/temp match after synchronous body */
        free(ck);
    }
}

static void nui_router_sync_meta(NuiRouter *r) {
    if (!r || !r->root_route) return;
    NuiRouteMatch *m = &r->cur_match;
    char *title = NULL;
    char *desc = NULL;
    int64_t status = m->matched ? 200 : 404;

    for (int i = 0; i < m->depth; i++) {
        NuiRoute *rt = m->chain[i];
        if (!rt) continue;
        if (rt->title_fn) {
            NuiRouteCtx *c = nui_rctx_alloc(r, rt, i, m, r->path, r->full_url, r->query, r->hash, 0, 0, 0);
            int64_t raw = nui_call_closure1(rt->title_fn, (int64_t)(uintptr_t)c);
            c->match = NULL;
            const char *ts = (const char *)(uintptr_t)raw;
            if (ts && ts[0]) nui_set_str(&title, ts);
        } else if (rt->title && rt->title[0]) {
            nui_set_str(&title, rt->title);
        }

        if (rt->description_fn) {
            NuiRouteCtx *c = nui_rctx_alloc(r, rt, i, m, r->path, r->full_url, r->query, r->hash, 0, 0, 0);
            int64_t raw = nui_call_closure1(rt->description_fn, (int64_t)(uintptr_t)c);
            c->match = NULL;
            const char *ds = (const char *)(uintptr_t)raw;
            if (ds && ds[0]) nui_set_str(&desc, ds);
        } else if (rt->description && rt->description[0]) {
            nui_set_str(&desc, rt->description);
        }

        if (rt->status > 0) status = rt->status;
    }

    NuiWindow *win = r->attached_win;
    if (!win && g_nui_active_app && g_nui_active_app->win_len > 0) win = g_nui_active_app->windows[0];
    if (win) {
        if (title) grace_nui_win_set_title(win, title);
        if (desc) grace_nui_win_set_description(win, desc);
        grace_nui_win_set_status(win, status);
    }
    free(title);
    free(desc);
}

static char *nui_router_compute_parent_url(NuiRouter *r, const NuiRouteMatch *m, const char *path) {
    if (!m || m->depth <= 0) return nui_strdup("/");
    char *segs[64];
    int sn = nui_split_path_segs(path ? path : "/", segs, 64);
    if (sn == 0) {
        nui_free_path_segs(segs, sn);
        return nui_strdup("/");
    }
    /* Strip leaf route's segments (at least 1) */
    NuiRoute *leaf = m->chain[m->depth - 1];
    char *lsegs[32];
    int ln = (leaf && leaf->kind != NUI_RK_INDEX) ? nui_split_path_segs(leaf->path, lsegs, 32) : 0;
    nui_free_path_segs(lsegs, ln);
    int keep = sn - (ln > 0 ? ln : 1);
    if (keep <= 0) {
        nui_free_path_segs(segs, sn);
        return nui_strdup("/");
    }
    GraceStrBuilder *sb = grace_sb_with_capacity(64);
    for (int i = 0; i < keep; i++) {
        grace_sb_push_byte(sb, '/');
        grace_sb_push_str(sb, segs[i]);
    }
    char *out = grace_sb_finish(sb);
    grace_sb_free(sb);
    nui_free_path_segs(segs, sn);
    return out;
}

static void nui_router_sync_route_tree(
    NuiRouter *r, int allow_loaders, int nav_mode,
    const char *prev_full_url, int prev_was_modal
) {
    if (!r || !r->root_route) return;
    nui_set_str(&r->last_redirect_url, "");

    /* Match & run `before_load` guards with redirect loop protection (max 8 hops) */
    for (int hop = 0; hop < 8; hop++) {
        nui_route_match_tree(r->root_route, r->path, &r->cur_match);
        char *redir = NULL;
        for (int i = 0; i < r->cur_match.depth; i++) {
            NuiRoute *rt = r->cur_match.chain[i];
            if (!rt || !rt->before_load_cb) continue;
            NuiRouteCtx *gctx = nui_rctx_alloc(r, rt, i, &r->cur_match, r->path, r->full_url, r->query, r->hash, 0, 0, 0);
            gctx->allow_redirect = 1;
            nui_call_closure1(rt->before_load_cb, (int64_t)(uintptr_t)gctx);
            gctx->allow_redirect = 0;
            gctx->match = NULL;
            if (gctx->redirect_url && gctx->redirect_url[0]) {
                redir = nui_strdup(gctx->redirect_url);
                break;
            }
        }
        if (!redir) break;

        nui_set_str(&r->last_redirect_url, redir);
        char *nf = NULL, *np = NULL, *nq = NULL, *nh = NULL;
        nui_router_parse_url(redir, &nf, &np, &nq, &nh);
        free(redir);
        int same = (r->full_url && strcmp(r->full_url, nf) == 0);
        free(r->full_url); r->full_url = nf;
        free(r->path);     r->path = np;
        free(r->query);    r->query = nq;
        free(r->hash);     r->hash = nh;
        if (same) break;
    }

    int cur_pres = nui_route_match_effective_pres(&r->cur_match);
    int cur_is_modal = nui_pres_is_modal(cur_pres);

    /* Maintain background URL for modal/sheet presentation */
    if (cur_is_modal) {
        if (nui_is_ssr_mode()) {
            char *p = nui_router_compute_parent_url(r, &r->cur_match, r->path);
            nui_set_str(&r->bg_full_url, p);
            free(p);
            r->modal_opened_via_push = 0;
        } else if (!prev_was_modal) {
            if (prev_full_url && prev_full_url[0] && strcmp(prev_full_url, r->full_url) != 0) {
                nui_set_str(&r->bg_full_url, prev_full_url);
                r->modal_opened_via_push = (nav_mode == 1) ? 1 : 0;
            } else if (!r->bg_full_url || !r->bg_full_url[0]) {
                char *p = nui_router_compute_parent_url(r, &r->cur_match, r->path);
                nui_set_str(&r->bg_full_url, p);
                free(p);
                r->modal_opened_via_push = 0;
            }
        }
        char *bg_p = NULL;
        nui_router_parse_url(r->bg_full_url ? r->bg_full_url : "/", NULL, &bg_p, NULL, NULL);
        nui_route_match_tree(r->root_route, bg_p, &r->bg_match);
        free(bg_p);
    } else {
        nui_set_str(&r->bg_full_url, r->full_url);
        r->modal_opened_via_push = 0;
        nui_route_match_clear(&r->bg_match);

        /* Record active tab and its per-tab remembered deep URL */
        for (int i = 0; i < r->cur_match.depth - 1; i++) {
            NuiRoute *rt = r->cur_match.chain[i];
            if (rt && rt->kind == NUI_RK_TABS) {
                NuiRoute *tab_ch = r->cur_match.chain[i + 1];
                if (tab_ch && tab_ch->tab_id && tab_ch->tab_id[0]) {
                    nui_set_str(&r->active_tab_id, tab_ch->tab_id);
                    NuiTabState *ts = nui_router_tab_state(r, tab_ch, 1);
                    if (ts) nui_set_str(&ts->last_url, r->full_url);
                }
            }
        }
    }

    r->load_gen++;
    if (allow_loaders) {
        nui_router_run_match_loaders(r, &r->cur_match, r->path, r->full_url, r->query, r->hash, 0, 0);
        if (cur_is_modal && r->bg_match.matched) {
            char *bf = NULL, *bp = NULL, *bq = NULL, *bh = NULL;
            nui_router_parse_url(r->bg_full_url ? r->bg_full_url : "/", &bf, &bp, &bq, &bh);
            nui_router_run_match_loaders(r, &r->bg_match, bp, bf, bq, bh, 0, 0);
            free(bf); free(bp); free(bq); free(bh);
        }
    }
    nui_router_sync_meta(r);
}

/* ---------- Declarative Rendering with `<Outlet />` Splicing & Modal/Sheet Overlay ---------- */

static GraceUiNode *nui_router_render_level(
    NuiRouter *r, NuiRouteMatch *m, int level,
    const char *path, const char *full_path, const char *query, const char *hash,
    int is_bg_render
);

static GraceUiNode *nui_ui_splice_outlet(
    GraceUiNode *node, NuiRouter *r, NuiRouteMatch *m, int level,
    const char *path, const char *full_path, const char *query, const char *hash,
    int is_bg_render
) {
    if (!node) return NULL;
    if (node->tag && strcmp(node->tag, "Outlet") == 0) {
        GraceUiNode *child_view = nui_router_render_level(r, m, level + 1, path, full_path, query, hash, is_bg_render);
        grace_ui_free(node);
        return child_view;
    }
    for (int64_t i = 0; i < node->child_len; i++) {
        node->children[i] = nui_ui_splice_outlet(node->children[i], r, m, level, path, full_path, query, hash, is_bg_render);
    }
    return node;
}

static GraceUiNode *nui_router_default_404(const char *path) {
    GraceUiNode *box = grace_ui_elem("VStack", "__grace_404", "");
    GraceUiNode *h = grace_ui_elem("Heading", "", "");
    grace_ui_set_prop_str(h, "text", "404 — Page Not Found");
    GraceUiNode *p = grace_ui_elem("Text", "", "");
    grace_ui_set_prop_str(p, "text", path ? path : "/");
    grace_ui_append_child(box, h);
    grace_ui_append_child(box, p);
    return box;
}

static GraceUiNode *nui_router_default_error(const char *msg) {
    GraceUiNode *box = grace_ui_elem("VStack", "__grace_error", "");
    GraceUiNode *h = grace_ui_elem("Heading", "", "");
    grace_ui_set_prop_str(h, "text", "Route Error");
    GraceUiNode *p = grace_ui_elem("Text", "", "");
    grace_ui_set_prop_str(p, "text", msg ? msg : "Unknown error");
    grace_ui_append_child(box, h);
    grace_ui_append_child(box, p);
    return box;
}

static int64_t nui_router_dismiss_trampoline(void *env, int64_t ev_i64) {
    (void)ev_i64;
    grace_nui_router_dismiss(env);
    return 0;
}

static int64_t nui_router_noop_trampoline(void *env, int64_t ev_i64) {
    (void)env; (void)ev_i64;
    return 0;
}

static GraceUiNode *nui_router_render_level(
    NuiRouter *r, NuiRouteMatch *m, int level,
    const char *path, const char *full_path, const char *query, const char *hash,
    int is_bg_render
) {
    if (!r || !m) return grace_ui_elem("Box", "", "");

    if (level >= m->depth) {
        if (!m->matched) {
            for (int j = m->depth - 1; j >= 0; j--) {
                NuiRoute *rt = m->chain[j];
                if (rt && rt->not_found_cb) {
                    NuiRouteCtx *c = nui_rctx_alloc(r, rt, j, m, path, full_path, query, hash, 0, 0, is_bg_render);
                    GraceUiNode *res = (GraceUiNode *)(uintptr_t)nui_call_closure1(rt->not_found_cb, (int64_t)(uintptr_t)c);
                    c->match = NULL;
                    return res ? res : nui_router_default_404(path);
                }
            }
            return nui_router_default_404(path);
        }
        return grace_ui_elem("Box", "", "");
    }

    NuiRoute *rt = m->chain[level];
    if (!rt) return grace_ui_elem("Box", "", "");

    /* Check loader error / pending boundaries */
    if (rt->loader_cb) {
        char *ck = nui_route_make_cache_key(rt, path, query);
        NuiLoaderEntry *le = nui_router_find_loader(r, rt, ck, 0);
        free(ck);
        if (le && le->state == 3) {
            for (int j = level; j >= 0; j--) {
                if (m->chain[j] && m->chain[j]->error_cb) {
                    NuiRouteCtx *ec = nui_rctx_alloc(r, rt, level, m, path, full_path, query, hash, 0, 0, is_bg_render);
                    ec->override_error = nui_strdup(le->error ? le->error : "");
                    GraceUiNode *res = (GraceUiNode *)(uintptr_t)nui_call_closure1(m->chain[j]->error_cb, (int64_t)(uintptr_t)ec);
                    ec->match = NULL;
                    return res ? res : nui_router_default_error(le->error);
                }
            }
            if (!rt->view_cb) return nui_router_default_error(le->error);
        } else if (le && le->state == 1 && (!le->data || !le->data[0])) {
            for (int j = level; j >= 0; j--) {
                if (m->chain[j] && m->chain[j]->pending_cb) {
                    NuiRouteCtx *pc = nui_rctx_alloc(r, rt, level, m, path, full_path, query, hash, 0, 0, is_bg_render);
                    GraceUiNode *res = (GraceUiNode *)(uintptr_t)nui_call_closure1(m->chain[j]->pending_cb, (int64_t)(uintptr_t)pc);
                    pc->match = NULL;
                    return res ? res : grace_ui_elem("Box", "", "");
                }
            }
        }
    }

    if (rt->view_cb) {
        NuiRouteCtx *ctx = nui_rctx_alloc(r, rt, level, m, path, full_path, query, hash, 0, 0, is_bg_render);
        GraceUiNode *node = (GraceUiNode *)(uintptr_t)nui_call_closure1(rt->view_cb, (int64_t)(uintptr_t)ctx);
        if (node) {
            node = nui_ui_splice_outlet(node, r, m, level, path, full_path, query, hash, is_bg_render);
        } else {
            node = grace_ui_elem("Box", "", "");
        }
        ctx->match = NULL;
        return node;
    }

    /* Container route without its own view_cb passes through directly to next level */
    return nui_router_render_level(r, m, level + 1, path, full_path, query, hash, is_bg_render);
}

void *grace_nui_router_render_view(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return grace_ui_elem("Box", "", "");
    nui_router_subscribe_active(r);
    if (!r->root_route) return grace_ui_elem("Box", "", "");
    if (r->cur_match.depth == 0) {
        nui_router_sync_route_tree(r, 1, 0, "/", 0);
    }

    int pres = nui_route_match_effective_pres(&r->cur_match);
    if (nui_pres_is_modal(pres)) {
        /* Render background route + dimmed backdrop + modal/sheet card in a ZStack */
        int modal_lvl = 0;
        for (int i = 0; i < r->cur_match.depth; i++) {
            if (r->cur_match.chain[i] && nui_pres_is_modal(r->cur_match.chain[i]->presentation)) {
                modal_lvl = i;
                break;
            }
        }
        char *bf = NULL, *bp = NULL, *bq = NULL, *bh = NULL;
        nui_router_parse_url(r->bg_full_url ? r->bg_full_url : "/", &bf, &bp, &bq, &bh);
        if (r->bg_match.depth == 0) nui_route_match_tree(r->root_route, bp, &r->bg_match);

        GraceUiNode *bg_node = nui_router_render_level(r, &r->bg_match, 0, bp, bf, bq, bh, 1);
        GraceUiNode *modal_node = nui_router_render_level(
            r, &r->cur_match, modal_lvl, r->path, r->full_url, r->query, r->hash, 0
        );
        free(bf); free(bp); free(bq); free(bh);

        GraceUiNode *zroot = grace_ui_elem("ZStack", "__grace_modal_root", "");
        NuiStyleSpec *zs = (NuiStyleSpec *)grace_nui_style_new();
        zs->base.w_kind = NUI_DIM_PCT; zs->base.w_val = 100.0f; zs->base.mask |= NUI_SM(NUI_SB_W);
        zs->base.h_kind = NUI_DIM_PCT; zs->base.h_val = 100.0f; zs->base.mask |= NUI_SM(NUI_SB_H);
        zs->base.flex_grow = 1.0f; zs->base.mask |= NUI_SM(NUI_SB_FLEX_GROW);
        grace_ui_set_style(zroot, zs);

        r->dismiss_cl.fn = (void *)nui_router_dismiss_trampoline;
        r->dismiss_cl.env = r;
        r->noop_cl.fn = (void *)nui_router_noop_trampoline;
        r->noop_cl.env = r;

        GraceUiNode *backdrop = grace_ui_elem("Box", "__grace_modal_backdrop", "");
        NuiStyleSpec *bs = (NuiStyleSpec *)grace_nui_style_new();
        bs->base.position = NUI_POS_ABSOLUTE; bs->base.mask |= NUI_SM(NUI_SB_POSITION);
        bs->base.top = bs->base.right = bs->base.bottom = bs->base.left = 0.0f;
        bs->base.mask |= NUI_SM(NUI_SB_TOP) | NUI_SM(NUI_SB_RIGHT) | NUI_SM(NUI_SB_BOTTOM) | NUI_SM(NUI_SB_LEFT);
        bs->base.z_index = 900; bs->base.mask |= NUI_SM(NUI_SB_Z_INDEX);
        bs->base.bg = nui_color_pack_u8(0, 0, 0, 144); bs->base.mask |= NUI_SM(NUI_SB_BG);
        bs->base.dir = NUI_DIR_COL; bs->base.mask |= NUI_SM(NUI_SB_DIR);
        bs->base.align_items = NUI_ALIGN_CENTER; bs->base.mask |= NUI_SM(NUI_SB_ALIGN_ITEMS);
        bs->base.justify = (pres == NUI_PRES_SHEET) ? NUI_JUSTIFY_END : NUI_JUSTIFY_CENTER;
        bs->base.mask |= NUI_SM(NUI_SB_JUSTIFY);
        if (pres == NUI_PRES_MODAL) {
            bs->base.pad[0] = bs->base.pad[1] = bs->base.pad[2] = bs->base.pad[3] = 24.0f;
            bs->base.mask |= NUI_SM(NUI_SB_PT) | NUI_SM(NUI_SB_PR) | NUI_SM(NUI_SB_PB) | NUI_SM(NUI_SB_PL);
        }
        grace_ui_set_style(backdrop, bs);
        grace_ui_set_prop_fn(backdrop, "on_click", (int64_t)(uintptr_t)&r->dismiss_cl, 1);

        GraceUiNode *card = grace_ui_elem("Box", "__grace_modal_card", "");
        NuiStyleSpec *cs = (NuiStyleSpec *)grace_nui_style_new();
        cs->base.dir = NUI_DIR_COL; cs->base.mask |= NUI_SM(NUI_SB_DIR);
        cs->base.w_kind = NUI_DIM_PCT; cs->base.w_val = 100.0f; cs->base.mask |= NUI_SM(NUI_SB_W);
        cs->base.max_w_kind = NUI_DIM_PX; cs->base.max_w_val = (pres == NUI_PRES_SHEET) ? 680.0f : 560.0f;
        cs->base.mask |= NUI_SM(NUI_SB_MAX_W);
        cs->base.bg = nui_color_pack_u8(17, 17, 20, 255); cs->base.mask |= NUI_SM(NUI_SB_BG);
        cs->base.border_w[0] = cs->base.border_w[1] = cs->base.border_w[2] = cs->base.border_w[3] = 1.0f;
        cs->base.border_color = nui_color_pack_u8(42, 42, 50, 255);
        cs->base.mask |= NUI_SM(NUI_SB_BORDER_T) | NUI_SM(NUI_SB_BORDER_R) | NUI_SM(NUI_SB_BORDER_B) |
                         NUI_SM(NUI_SB_BORDER_L) | NUI_SM(NUI_SB_BORDER_COLOR);
        cs->base.radius = (pres == NUI_PRES_SHEET) ? 16.0f : 12.0f;
        cs->base.mask |= NUI_SM(NUI_SB_RADIUS);
        cs->base.shadow_mode = 4;
        cs->base.shadow_blur = 32.0f; cs->base.shadow_y = 12.0f;
        cs->base.shadow_color = nui_color_pack_u8(0, 0, 0, 115);
        cs->base.mask |= NUI_SM(NUI_SB_SHADOW);
        cs->base.overflow_mode = NUI_OVERFLOW_HIDDEN;
        cs->base.mask |= NUI_SM(NUI_SB_OVERFLOW);
        grace_ui_set_style(card, cs);
        grace_ui_set_prop_fn(card, "on_click", (int64_t)(uintptr_t)&r->noop_cl, 1);

        grace_ui_append_child(card, modal_node);
        grace_ui_append_child(backdrop, card);
        grace_ui_append_child(zroot, bg_node);
        grace_ui_append_child(zroot, backdrop);
        return zroot;
    }

    return nui_router_render_level(r, &r->cur_match, 0, r->path, r->full_url, r->query, r->hash, 0);
}

/* ---------- Automatic SSG Route Tree Discovery ---------- */

static void nui_route_collect_rec(NuiRouter *r, NuiRoute *node, const char *prefix) {
    if (!r || !node) return;

    /* Explicit prerender paths override/augment discovery */
    for (int i = 0; i < node->prerender_path_len; i++) {
        grace_nui_router_route(r, node->prerender_paths[i]);
    }

    /* Do not auto-prerender modals/sheets unless explicit prerender_path was provided */
    if (nui_pres_is_modal(node->presentation)) return;

    if (node->kind == NUI_RK_INDEX) {
        grace_nui_router_route(r, (prefix && prefix[0]) ? prefix : "/");
        return;
    }

    char *psegs[32];
    int plen = nui_split_path_segs(node->path, psegs, 32);

    /* Check if this route segment contains a dynamic `:param` or `*wildcard` */
    int has_wild = 0;
    int param_idx = -1;
    for (int i = 0; i < plen; i++) {
        if (psegs[i][0] == '*') has_wild = 1;
        else if (psegs[i][0] == ':' && param_idx < 0) param_idx = i;
    }

    if (has_wild) {
        nui_free_path_segs(psegs, plen);
        return;
    }

    if (param_idx >= 0) {
        for (int pi = 0; pi < node->prerender_param_len; pi++) {
            const char *pval = node->prerender_params[pi];
            GraceStrBuilder *sb = grace_sb_with_capacity(64);
            if (prefix && prefix[0] && strcmp(prefix, "/") != 0) grace_sb_push_str(sb, prefix);
            for (int j = 0; j < plen; j++) {
                grace_sb_push_byte(sb, '/');
                if (j == param_idx) grace_sb_push_str(sb, pval);
                else grace_sb_push_str(sb, psegs[j]);
            }
            if (sb->len == 0) grace_sb_push_byte(sb, '/');
            char *next_p = grace_sb_finish(sb);
            grace_sb_free(sb);
            if (node->child_len == 0) {
                grace_nui_router_route(r, next_p);
            } else {
                for (int c = 0; c < node->child_len; c++) nui_route_collect_rec(r, node->children[c], next_p);
            }
            free(next_p);
        }
        nui_free_path_segs(psegs, plen);
        return;
    }

    GraceStrBuilder *sb = grace_sb_with_capacity(64);
    if (prefix && prefix[0] && strcmp(prefix, "/") != 0) grace_sb_push_str(sb, prefix);
    for (int j = 0; j < plen; j++) {
        grace_sb_push_byte(sb, '/');
        grace_sb_push_str(sb, psegs[j]);
    }
    if (sb->len == 0) grace_sb_push_byte(sb, '/');
    char *next_p = grace_sb_finish(sb);
    grace_sb_free(sb);
    nui_free_path_segs(psegs, plen);

    if (node->child_len == 0) {
        if (node->kind == NUI_RK_SCREEN) grace_nui_router_route(r, next_p);
    } else {
        for (int c = 0; c < node->child_len; c++) {
            nui_route_collect_rec(r, node->children[c], next_p);
        }
    }
    free(next_p);
}

static void nui_router_collect_ssg_routes(NuiRouter *r) {
    if (!r || !r->root_route) return;
    r->ssg_collected = 1;
    nui_route_collect_rec(r, r->root_route, "");
}

/* ---------- Declarative `Router` Extensions ---------- */

void *grace_nui_router_from_routes(void *root_p) {
    NuiRouter *r = (NuiRouter *)grace_nui_router_new("/");
    r->root_route = (NuiRoute *)root_p;
    r->ssg_collected = 0;
    if (r->root_route) {
        nui_router_sync_route_tree(r, 1, 0, "", 0);
        if (r->hist_len > 0) {
            free(r->history[0]);
            r->history[0] = nui_strdup(r->full_url);
        }
    }
    return r;
}

void grace_nui_router_set_root(void *rp, void *root_p) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return;
    r->root_route = (NuiRoute *)root_p;
    r->ssg_collected = 0;
    if (r->root_route) {
        nui_router_sync_route_tree(r, 1, 0, "", 0);
    }
    nui_router_notify(r);
}

void grace_nui_router_preload(void *rp, const char *url) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r || !r->root_route || !url || !url[0]) return;
    char *nf = NULL, *np = NULL, *nq = NULL, *nh = NULL;
    nui_router_parse_url(url, &nf, &np, &nq, &nh);
    NuiRouteMatch pm;
    memset(&pm, 0, sizeof(pm));
    nui_route_match_tree(r->root_route, np, &pm);
    if (pm.matched) {
        nui_router_run_match_loaders(r, &pm, np, nf, nq, nh, 1, 0);
    }
    nui_route_match_clear(&pm);
    free(nf); free(np); free(nq); free(nh);
}

void grace_nui_router_set_preload(void *rp, const char *mode) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return;
    r->preload_mode = (mode && strcmp(mode, "off") == 0) ? 0 : 1;
}

void grace_nui_router_invalidate(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return;
    for (int i = 0; i < r->loader_len; i++) {
        r->loaders[i].updated_ms = 0;
        r->loaders[i].state = 0;
    }
    r->load_gen++;
    if (r->root_route) {
        nui_router_run_match_loaders(r, &r->cur_match, r->path, r->full_url, r->query, r->hash, 0, 1);
    }
    nui_router_notify(r);
}

static NuiRoute *nui_router_find_tabs_node(NuiRouter *r) {
    if (!r) return NULL;
    for (int i = r->cur_match.depth - 1; i >= 0; i--) {
        if (r->cur_match.chain[i] && r->cur_match.chain[i]->kind == NUI_RK_TABS) {
            return r->cur_match.chain[i];
        }
    }
    return nui_find_any_tabs(r->root_route);
}

void grace_nui_router_select_tab(void *rp, const char *tab_id) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r || !tab_id || !tab_id[0]) return;
    NuiRoute *tabs = nui_router_find_tabs_node(r);
    if (!tabs) return;
    NuiRoute *target = NULL;
    for (int i = 0; i < tabs->child_len; i++) {
        NuiRoute *ch = tabs->children[i];
        if (ch && ch->tab_id && strcmp(ch->tab_id, tab_id) == 0) {
            target = ch;
            break;
        }
    }
    if (!target) return;

    char *root_href = nui_route_full_static_path(target);
    int is_already_active = (r->active_tab_id && strcmp(r->active_tab_id, tab_id) == 0 &&
                             !nui_pres_is_modal(nui_route_match_effective_pres(&r->cur_match)));
    if (is_already_active) {
        /* Standard iOS/Android behavior: tapping active tab pops to its root! */
        NuiTabState *ts = nui_router_tab_state(r, target, 1);
        if (ts) nui_set_str(&ts->last_url, root_href);
        if (!r->full_url || strcmp(r->full_url, root_href) != 0) {
            nui_router_apply(r, root_href, 1);
        }
    } else {
        NuiTabState *ts = nui_router_tab_state(r, target, 0);
        const char *dest = (ts && ts->last_url && ts->last_url[0]) ? ts->last_url : root_href;
        nui_router_apply(r, dest, 1);
    }
    free(root_href);
}

char *grace_nui_router_active_tab(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return nui_strdup("");
    nui_router_subscribe_active(r);
    return nui_strdup(r->active_tab_id ? r->active_tab_id : "");
}

int64_t grace_nui_router_is_modal(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return 0;
    nui_router_subscribe_active(r);
    return nui_pres_is_modal(nui_route_match_effective_pres(&r->cur_match)) ? 1 : 0;
}

void grace_nui_router_dismiss(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return;
    if (!nui_pres_is_modal(nui_route_match_effective_pres(&r->cur_match))) return;
    if (r->modal_opened_via_push && r->hist_idx > 0) {
        grace_nui_router_back(r);
        return;
    }
    const char *bg = (r->bg_full_url && r->bg_full_url[0]) ? r->bg_full_url : "/";
    nui_router_apply(r, bg, 2);
}

static int64_t nui_router_compute_stack_depth(NuiRouter *r) {
    if (!r) return 0;
    if (!r->root_route || r->cur_match.depth <= 0) {
        return (int64_t)(r->hist_idx + 1);
    }
    /* Find nearest enclosing NUI_RK_STACK (or start from root 0) */
    int base_idx = 0;
    for (int i = r->cur_match.depth - 1; i >= 0; i--) {
        if (r->cur_match.chain[i] && r->cur_match.chain[i]->kind == NUI_RK_STACK) {
            base_idx = i;
            break;
        }
    }
    int64_t depth = 1;
    for (int i = base_idx + 1; i < r->cur_match.depth; i++) {
        NuiRoute *rt = r->cur_match.chain[i];
        if (!rt || rt->kind == NUI_RK_INDEX) continue;
        char *segs[16];
        int sn = nui_split_path_segs(rt->path, segs, 16);
        nui_free_path_segs(segs, sn);
        if (sn > 0) depth++;
    }
    return depth;
}

int64_t grace_nui_router_stack_depth(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return 0;
    nui_router_subscribe_active(r);
    return nui_router_compute_stack_depth(r);
}

void grace_nui_router_pop(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return;
    if (nui_pres_is_modal(nui_route_match_effective_pres(&r->cur_match))) {
        grace_nui_router_dismiss(r);
        return;
    }
    int64_t depth = nui_router_compute_stack_depth(r);
    if (depth <= 1 && r->hist_idx <= 0) return;

    /* If we have a previous history entry inside the same stack/tab, use browser/history back */
    if (r->hist_idx > 0 && r->root_route) {
        const char *prev_url = r->history[r->hist_idx - 1];
        char *pp = NULL;
        nui_router_parse_url(prev_url, NULL, &pp, NULL, NULL);
        NuiRouteMatch pm;
        memset(&pm, 0, sizeof(pm));
        nui_route_match_tree(r->root_route, pp, &pm);
        free(pp);
        int same_tab = 1;
        if (r->active_tab_id && r->active_tab_id[0]) {
            same_tab = 0;
            for (int i = 0; i < pm.depth - 1; i++) {
                if (pm.chain[i] && pm.chain[i]->kind == NUI_RK_TABS && pm.chain[i + 1] &&
                    pm.chain[i + 1]->tab_id && strcmp(pm.chain[i + 1]->tab_id, r->active_tab_id) == 0) {
                    same_tab = 1;
                    break;
                }
            }
        }
        nui_route_match_clear(&pm);
        if (same_tab) {
            grace_nui_router_back(r);
            return;
        }
    } else if (r->hist_idx > 0 && !r->root_route) {
        grace_nui_router_back(r);
        return;
    }

    /* Deep-link stack reconstruction: synthesize logical parent URL */
    if (depth > 1) {
        char *parent_url = nui_router_compute_parent_url(r, &r->cur_match, r->path);
        if (parent_url && (!r->path || strcmp(parent_url, r->path) != 0)) {
            nui_router_apply(r, parent_url, 2);
        }
        free(parent_url);
    }
}

int64_t grace_nui_router_scroll_x(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return nui_f64_to_bits(0.0);
    NuiWindow *win = r->attached_win;
    if (win && win->root) {
        NuiElem *sc = nui_find_primary_scroll(win->root);
        if (sc) return nui_f64_to_bits(sc->scroll_x);
    }
    if (r->hist_idx >= 0 && r->hist_idx < r->hist_len) {
        return nui_f64_to_bits(r->hist_sx[r->hist_idx]);
    }
    return nui_f64_to_bits(0.0);
}

int64_t grace_nui_router_scroll_y(void *rp) {
    NuiRouter *r = (NuiRouter *)rp;
    if (!r) return nui_f64_to_bits(0.0);
    NuiWindow *win = r->attached_win;
    if (win && win->root) {
        NuiElem *sc = nui_find_primary_scroll(win->root);
        if (sc) return nui_f64_to_bits(sc->scroll_y);
    }
    if (r->hist_idx >= 0 && r->hist_idx < r->hist_len) {
        return nui_f64_to_bits(r->hist_sy[r->hist_idx]);
    }
    return nui_f64_to_bits(0.0);
}

/* ---------- Declarative `Route` Builder C API (`grace_nui_route_*`) ---------- */

void *grace_nui_route_new(int64_t kind, const char *path) {
    NuiRoute *rt = (NuiRoute *)calloc(1, sizeof(NuiRoute));
    rt->kind = (int)kind;
    rt->path = nui_strdup(path ? path : "");
    rt->presentation = NUI_PRES_PUSH;
    return rt;
}

void *grace_nui_route_child(void *rp, void *ch_p) {
    NuiRoute *rt = (NuiRoute *)rp;
    NuiRoute *ch = (NuiRoute *)ch_p;
    if (!rt || !ch) return rp;
    ch->parent = rt;
    if (rt->child_len >= rt->child_cap) {
        rt->child_cap = rt->child_cap ? rt->child_cap * 2 : 8;
        rt->children = (NuiRoute **)realloc(rt->children, (size_t)rt->child_cap * sizeof(NuiRoute *));
    }
    rt->children[rt->child_len++] = ch;
    return rp;
}

void *grace_nui_route_tab(void *rp, const char *id, const char *label, const char *icon, void *ch_p) {
    NuiRoute *ch = (NuiRoute *)ch_p;
    if (ch) {
        nui_set_str(&ch->tab_id, id ? id : "");
        nui_set_str(&ch->tab_label, label ? label : "");
        nui_set_str(&ch->tab_icon, icon ? icon : "");
    }
    return grace_nui_route_child(rp, ch_p);
}

void *grace_nui_route_id(void *rp, const char *id) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) nui_set_str(&rt->id, id ? id : "");
    return rp;
}

void *grace_nui_route_title(void *rp, const char *title) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) nui_set_str(&rt->title, title ? title : "");
    return rp;
}

void *grace_nui_route_title_fn(void *rp, int64_t cb_i64) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->title_fn = (GraceClosure *)(uintptr_t)cb_i64;
    return rp;
}

void *grace_nui_route_description(void *rp, const char *desc) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) nui_set_str(&rt->description, desc ? desc : "");
    return rp;
}

void *grace_nui_route_description_fn(void *rp, int64_t cb_i64) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->description_fn = (GraceClosure *)(uintptr_t)cb_i64;
    return rp;
}

void *grace_nui_route_status(void *rp, int64_t code) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->status = code;
    return rp;
}

void *grace_nui_route_presentation(void *rp, const char *mode) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (!rt || !mode) return rp;
    if (strcmp(mode, "replace") == 0) rt->presentation = NUI_PRES_REPLACE;
    else if (strcmp(mode, "modal") == 0) rt->presentation = NUI_PRES_MODAL;
    else if (strcmp(mode, "sheet") == 0) rt->presentation = NUI_PRES_SHEET;
    else rt->presentation = NUI_PRES_PUSH;
    return rp;
}

void *grace_nui_route_view(void *rp, int64_t cb_i64) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->view_cb = (GraceClosure *)(uintptr_t)cb_i64;
    return rp;
}

void *grace_nui_route_pending(void *rp, int64_t cb_i64) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->pending_cb = (GraceClosure *)(uintptr_t)cb_i64;
    return rp;
}

void *grace_nui_route_error_view(void *rp, int64_t cb_i64) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->error_cb = (GraceClosure *)(uintptr_t)cb_i64;
    return rp;
}

void *grace_nui_route_not_found(void *rp, int64_t cb_i64) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->not_found_cb = (GraceClosure *)(uintptr_t)cb_i64;
    return rp;
}

void *grace_nui_route_before_load(void *rp, int64_t cb_i64) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->before_load_cb = (GraceClosure *)(uintptr_t)cb_i64;
    return rp;
}

void *grace_nui_route_loader(void *rp, int64_t cb_i64) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->loader_cb = (GraceClosure *)(uintptr_t)cb_i64;
    return rp;
}

void *grace_nui_route_stale_ms(void *rp, int64_t ms) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (rt) rt->stale_ms = ms > 0 ? ms : 0;
    return rp;
}

void *grace_nui_route_prerender_param(void *rp, const char *val) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (!rt || !val) return rp;
    if (rt->prerender_param_len >= rt->prerender_param_cap) {
        rt->prerender_param_cap = rt->prerender_param_cap ? rt->prerender_param_cap * 2 : 8;
        rt->prerender_params = (char **)realloc(rt->prerender_params, (size_t)rt->prerender_param_cap * sizeof(char *));
    }
    rt->prerender_params[rt->prerender_param_len++] = nui_strdup(val);
    return rp;
}

void *grace_nui_route_prerender_path(void *rp, const char *path) {
    NuiRoute *rt = (NuiRoute *)rp;
    if (!rt || !path) return rp;
    if (rt->prerender_path_len >= rt->prerender_path_cap) {
        rt->prerender_path_cap = rt->prerender_path_cap ? rt->prerender_path_cap * 2 : 8;
        rt->prerender_paths = (char **)realloc(rt->prerender_paths, (size_t)rt->prerender_path_cap * sizeof(char *));
    }
    rt->prerender_paths[rt->prerender_path_len++] = nui_strdup(path);
    return rp;
}

/* ---------- Declarative `RouteCtx` C API (`grace_nui_rctx_*`) ---------- */

static const char *nui_rctx_find_param_raw(NuiRouteCtx *ctx, const char *name) {
    if (!ctx || !name || !name[0]) return NULL;
    for (int i = 0; i < ctx->param_len; i++) {
        if (ctx->params[i].key && strcmp(ctx->params[i].key, name) == 0) {
            return ctx->params[i].val;
        }
    }
    return NULL;
}

char *grace_nui_rctx_path(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    return nui_strdup(c && c->path ? c->path : "/");
}

char *grace_nui_rctx_full_path(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    return nui_strdup(c && c->full_path ? c->full_path : "/");
}

char *grace_nui_rctx_param(void *cp, const char *name) {
    const char *v = nui_rctx_find_param_raw((NuiRouteCtx *)cp, name);
    return nui_strdup(v ? v : "");
}

int64_t grace_nui_rctx_param_i64(void *cp, const char *name, int64_t def) {
    const char *v = nui_rctx_find_param_raw((NuiRouteCtx *)cp, name);
    if (!v || !v[0]) return def;
    char *end = NULL;
    long long parsed = strtoll(v, &end, 10);
    if (!end || end == v || *end != '\0') return def;
    return (int64_t)parsed;
}

int64_t grace_nui_rctx_param_f64(void *cp, const char *name, int64_t def_bits) {
    const char *v = nui_rctx_find_param_raw((NuiRouteCtx *)cp, name);
    if (!v || !v[0]) return def_bits;
    char *end = NULL;
    double parsed = strtod(v, &end);
    if (!end || end == v || *end != '\0') return def_bits;
    return nui_f64_to_bits(parsed);
}

static int nui_parse_bool_str(const char *v, int def) {
    if (!v || !v[0]) return def;
    if (strcmp(v, "1") == 0 || strcmp(v, "true") == 0 || strcmp(v, "yes") == 0 || strcmp(v, "on") == 0) return 1;
    if (strcmp(v, "0") == 0 || strcmp(v, "false") == 0 || strcmp(v, "no") == 0 || strcmp(v, "off") == 0) return 0;
    return def;
}

int64_t grace_nui_rctx_param_bool(void *cp, const char *name, int64_t def) {
    const char *v = nui_rctx_find_param_raw((NuiRouteCtx *)cp, name);
    return (int64_t)nui_parse_bool_str(v, def ? 1 : 0);
}

char *grace_nui_rctx_search(void *cp, const char *key) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c) return nui_strdup("");
    return nui_router_query_param(c->query, key);
}

char *grace_nui_rctx_search_or(void *cp, const char *key, const char *def) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c) return nui_strdup(def ? def : "");
    char *v = nui_router_query_param(c->query, key);
    if (!v || !v[0]) {
        free(v);
        return nui_strdup(def ? def : "");
    }
    return v;
}

int64_t grace_nui_rctx_search_i64(void *cp, const char *key, int64_t def) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c) return def;
    char *v = nui_router_query_param(c->query, key);
    if (!v || !v[0]) { free(v); return def; }
    char *end = NULL;
    long long parsed = strtoll(v, &end, 10);
    int ok = (end && end != v && *end == '\0');
    free(v);
    return ok ? (int64_t)parsed : def;
}

int64_t grace_nui_rctx_search_bool(void *cp, const char *key, int64_t def) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c) return def ? 1 : 0;
    char *v = nui_router_query_param(c->query, key);
    int r = nui_parse_bool_str(v, def ? 1 : 0);
    free(v);
    return (int64_t)r;
}

char *grace_nui_rctx_hash(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    return nui_strdup(c && c->hash ? c->hash : "");
}

char *grace_nui_rctx_data(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c || !c->router || !c->cache_key) return nui_strdup("");
    NuiLoaderEntry *le = nui_router_find_loader(c->router, c->route, c->cache_key, 0);
    return nui_strdup(le && le->data ? le->data : "");
}

int64_t grace_nui_rctx_is_pending(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c || !c->router || !c->cache_key) return 0;
    NuiLoaderEntry *le = nui_router_find_loader(c->router, c->route, c->cache_key, 0);
    return (le && le->state == 1) ? 1 : 0;
}

char *grace_nui_rctx_error(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c) return nui_strdup("");
    if (c->override_error) return nui_strdup(c->override_error);
    if (!c->router || !c->cache_key) return nui_strdup("");
    NuiLoaderEntry *le = nui_router_find_loader(c->router, c->route, c->cache_key, 0);
    return nui_strdup(le && le->error ? le->error : "");
}

int64_t grace_nui_rctx_is_ssr(void *cp) {
    (void)cp;
    return nui_is_ssr_mode() ? 1 : 0;
}

void *grace_nui_rctx_outlet(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c || !c->router || !c->match) return grace_ui_elem("Box", "", "");
    return nui_router_render_level(
        c->router, c->match, c->level + 1,
        c->path, c->full_path, c->query, c->hash, c->is_bg_render
    );
}

void *grace_nui_rctx_router(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    return c ? (void *)c->router : (void *)g_nui_active_router;
}

static int nui_router_cache_key_is_active(NuiRouter *r, NuiRoute *rt, const char *ck) {
    if (!r || !ck) return 0;
    for (int i = 0; i < r->cur_match.depth; i++) {
        if (r->cur_match.chain[i] == rt) {
            char *cur_ck = nui_route_make_cache_key(rt, r->path, r->query);
            int eq = (strcmp(cur_ck, ck) == 0);
            free(cur_ck);
            if (eq) return 1;
        }
    }
    return 0;
}

void grace_nui_rctx_set_data(void *cp, const char *val) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c || !c->router || !c->cache_key) return;
    NuiRouter *r = c->router;
    NuiLoaderEntry *le = nui_router_find_loader(r, c->route, c->cache_key, 1);
    if (!le) return;
    if (!c->is_preload && le->load_gen > c->load_gen) return; /* stale async response ignored */

    nui_set_str(&le->data, val ? val : "");
    nui_set_str(&le->error, "");
    le->state = 2;
    le->updated_ms = nui_now_ms();
    le->load_gen = c->load_gen;

    if (nui_is_ssr_mode()) {
        NuiApp *app = (r->attached_win && r->attached_win->app) ? r->attached_win->app : g_nui_active_app;
        if (app) {
            size_t sk_len = strlen(c->cache_key) + 5;
            char *sk = (char *)malloc(sk_len);
            snprintf(sk, sk_len, "__r:%s", c->cache_key);
            grace_nui_app_set_ssr_data(app, sk, val ? val : "");
            free(sk);
        }
        return;
    }

    if (!c->is_preload || nui_router_cache_key_is_active(r, c->route, c->cache_key)) {
        nui_router_sync_meta(r);
        nui_router_notify(r);
        NuiApp *app = (r->attached_win && r->attached_win->app) ? r->attached_win->app : g_nui_active_app;
        if (app) nui_app_flush_dirty_windows(app);
    }
}

void grace_nui_rctx_set_error(void *cp, const char *msg) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c || !c->router || !c->cache_key) return;
    NuiRouter *r = c->router;
    NuiLoaderEntry *le = nui_router_find_loader(r, c->route, c->cache_key, 1);
    if (!le) return;
    if (!c->is_preload && le->load_gen > c->load_gen) return;

    nui_set_str(&le->error, msg ? msg : "error");
    le->state = 3;
    le->updated_ms = nui_now_ms();
    le->load_gen = c->load_gen;

    if (!nui_is_ssr_mode() && (!c->is_preload || nui_router_cache_key_is_active(r, c->route, c->cache_key))) {
        nui_router_notify(r);
        NuiApp *app = (r->attached_win && r->attached_win->app) ? r->attached_win->app : g_nui_active_app;
        if (app) nui_app_flush_dirty_windows(app);
    }
}

void grace_nui_rctx_redirect(void *cp, const char *url) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c || !url || !url[0]) return;
    if (c->allow_redirect) {
        nui_set_str(&c->redirect_url, url);
    } else if (c->router) {
        nui_router_apply(c->router, url, 2);
    }
}

void grace_nui_rctx_navigate(void *cp, const char *url) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c || !c->router || !url || !url[0]) return;
    nui_router_apply(c->router, url, 1);
}

void grace_nui_rctx_dismiss(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (c && c->router) grace_nui_router_dismiss(c->router);
}

void grace_nui_rctx_set_title(void *cp, const char *title) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    NuiWindow *win = (c && c->router) ? c->router->attached_win : NULL;
    if (!win && g_nui_active_app && g_nui_active_app->win_len > 0) win = g_nui_active_app->windows[0];
    if (win) grace_nui_win_set_title(win, title);
}

void grace_nui_rctx_set_description(void *cp, const char *desc) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    NuiWindow *win = (c && c->router) ? c->router->attached_win : NULL;
    if (!win && g_nui_active_app && g_nui_active_app->win_len > 0) win = g_nui_active_app->windows[0];
    if (win) grace_nui_win_set_description(win, desc);
}

void grace_nui_rctx_set_status(void *cp, int64_t code) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    NuiWindow *win = (c && c->router) ? c->router->attached_win : NULL;
    if (!win && g_nui_active_app && g_nui_active_app->win_len > 0) win = g_nui_active_app->windows[0];
    if (win) grace_nui_win_set_status(win, code);
}

static NuiRoute *nui_rctx_tabs_node(NuiRouteCtx *c) {
    if (!c) return NULL;
    NuiRoute *t = nui_find_enclosing_tabs(c->route);
    if (t) return t;
    return c->router ? nui_router_find_tabs_node(c->router) : NULL;
}

char *grace_nui_rctx_active_tab(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    return (c && c->router) ? grace_nui_router_active_tab(c->router) : nui_strdup("");
}

int64_t grace_nui_rctx_tab_count(void *cp) {
    NuiRoute *t = nui_rctx_tabs_node((NuiRouteCtx *)cp);
    return t ? (int64_t)t->child_len : 0;
}

char *grace_nui_rctx_tab_id(void *cp, int64_t idx) {
    NuiRoute *t = nui_rctx_tabs_node((NuiRouteCtx *)cp);
    if (!t || idx < 0 || idx >= t->child_len || !t->children[idx]) return nui_strdup("");
    return nui_strdup(t->children[idx]->tab_id ? t->children[idx]->tab_id : "");
}

char *grace_nui_rctx_tab_label(void *cp, int64_t idx) {
    NuiRoute *t = nui_rctx_tabs_node((NuiRouteCtx *)cp);
    if (!t || idx < 0 || idx >= t->child_len || !t->children[idx]) return nui_strdup("");
    return nui_strdup(t->children[idx]->tab_label ? t->children[idx]->tab_label : "");
}

char *grace_nui_rctx_tab_icon(void *cp, int64_t idx) {
    NuiRoute *t = nui_rctx_tabs_node((NuiRouteCtx *)cp);
    if (!t || idx < 0 || idx >= t->child_len || !t->children[idx]) return nui_strdup("");
    return nui_strdup(t->children[idx]->tab_icon ? t->children[idx]->tab_icon : "");
}

char *grace_nui_rctx_tab_href(void *cp, int64_t idx) {
    NuiRoute *t = nui_rctx_tabs_node((NuiRouteCtx *)cp);
    if (!t || idx < 0 || idx >= t->child_len || !t->children[idx]) return nui_strdup("/");
    return nui_route_full_static_path(t->children[idx]);
}

void grace_nui_rctx_select_tab(void *cp, const char *tab_id) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (c && c->router) grace_nui_router_select_tab(c->router, tab_id);
}

int64_t grace_nui_rctx_stack_depth(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    return (c && c->router) ? grace_nui_router_stack_depth(c->router) : 0;
}

int64_t grace_nui_rctx_can_pop(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c || !c->router) return 0;
    if (grace_nui_router_is_modal(c->router)) return 1;
    if (grace_nui_router_stack_depth(c->router) > 1) return 1;
    return grace_nui_router_can_back(c->router);
}

void grace_nui_rctx_pop(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (c && c->router) grace_nui_router_pop(c->router);
}

int64_t grace_nui_rctx_is_modal(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    if (!c) return 0;
    if (c->is_bg_render) return 0;
    return (c->router) ? grace_nui_router_is_modal(c->router) : 0;
}

char *grace_nui_rctx_presentation(void *cp) {
    NuiRouteCtx *c = (NuiRouteCtx *)cp;
    int p = (c && c->router) ? nui_route_match_effective_pres(&c->router->cur_match) : NUI_PRES_PUSH;
    if (p == NUI_PRES_REPLACE) return nui_strdup("replace");
    if (p == NUI_PRES_MODAL)   return nui_strdup("modal");
    if (p == NUI_PRES_SHEET)   return nui_strdup("sheet");
    return nui_strdup("push");
}

/* ---------- Responsive CSS Flexbox/Grid SSR Renderer (`nui_ssr_*`) ---------- */

typedef struct NuiSsrCssTable {
    char **keys;    /* full rule body (e.g. ":hover{...}:focus{...}") */
    int len;
    int cap;
    GraceStrBuilder *css;
} NuiSsrCssTable;

static void nui_ssr_css_init(NuiSsrCssTable *t) {
    memset(t, 0, sizeof(*t));
    t->css = grace_sb_with_capacity(1024);
}

static void nui_ssr_css_free(NuiSsrCssTable *t) {
    for (int i = 0; i < t->len; i++) free(t->keys[i]);
    free(t->keys);
    grace_sb_free(t->css);
}

static void nui_ssr_push_num(GraceStrBuilder *sb, double v, int prec) {
    char buf[48];
    if (nui_fabsd(v) < 1e-6) {
        grace_sb_push_byte(sb, '0');
        return;
    }
    snprintf(buf, sizeof(buf), prec == 4 ? "%.4f" : "%.2f", v);
    char *dot = strchr(buf, '.');
    if (dot) {
        size_t l = strlen(buf);
        while (l > 0 && buf[l - 1] == '0') buf[--l] = '\0';
        if (l > 0 && buf[l - 1] == '.') buf[--l] = '\0';
    }
    grace_sb_push_str(sb, buf);
}

static void nui_ssr_push_color(GraceStrBuilder *sb, NuiColor c) {
    if (!c.set || c.a <= 0.001f) {
        grace_sb_push_mem(sb, "transparent", 11);
        return;
    }
    int r = (int)llround(nui_clampd(c.r, 0.0, 1.0) * 255.0);
    int g = (int)llround(nui_clampd(c.g, 0.0, 1.0) * 255.0);
    int b = (int)llround(nui_clampd(c.b, 0.0, 1.0) * 255.0);
    char buf[48];
    if (c.a >= 0.998f) {
        snprintf(buf, sizeof(buf), "#%02x%02x%02x", r, g, b);
    } else {
        snprintf(buf, sizeof(buf), "rgba(%d,%d,%d,%.3f)", r, g, b, c.a);
    }
    grace_sb_push_str(sb, buf);
}

static void nui_ssr_push_dim(GraceStrBuilder *sb, const char *prop, NuiDim d) {
    if (d.kind == NUI_DIM_AUTO) return;
    grace_sb_push_str(sb, prop);
    grace_sb_push_byte(sb, ':');
    nui_ssr_push_num(sb, d.val, 2);
    if (d.kind == NUI_DIM_PCT) grace_sb_push_byte(sb, '%');
    else grace_sb_push_mem(sb, "px", 2);
    grace_sb_push_byte(sb, ';');
}

static const char *nui_ssr_justify_css(int j) {
    switch (j) {
        case NUI_JUSTIFY_CENTER:  return "center";
        case NUI_JUSTIFY_END:     return "flex-end";
        case NUI_JUSTIFY_BETWEEN: return "space-between";
        case NUI_JUSTIFY_AROUND:  return "space-around";
        case NUI_JUSTIFY_EVENLY:  return "space-evenly";
        default:                  return "flex-start";
    }
}

static const char *nui_ssr_align_css(int a) {
    switch (a) {
        case NUI_ALIGN_START:  return "flex-start";
        case NUI_ALIGN_CENTER: return "center";
        case NUI_ALIGN_END:    return "flex-end";
        default:               return "stretch";
    }
}

static void nui_ssr_push_state_decls(GraceStrBuilder *sb, const NuiStyleBase *b, int dark_now) {
    if (!b || b->mask == 0) return;
    uint64_t m = b->mask;
    if (m & NUI_SM(NUI_SB_BG)) {
        NuiColor c = nui_color_unpack(b->bg);
        if (c.set) {
            grace_sb_push_mem(sb, "background:", 11);
            nui_ssr_push_color(sb, c);
            grace_sb_push_mem(sb, "!important;", 11);
        }
    }
    if (m & NUI_SM(NUI_SB_GRAD)) {
        NuiColor c1 = nui_color_unpack(b->grad_from);
        NuiColor c2 = nui_color_unpack(b->grad_to);
        if (c1.set && c2.set) {
            grace_sb_push_mem(sb, "background:linear-gradient(", 27);
            nui_ssr_push_num(sb, b->grad_angle, 2);
            grace_sb_push_mem(sb, "deg,", 4);
            nui_ssr_push_color(sb, c1);
            grace_sb_push_byte(sb, ',');
            nui_ssr_push_color(sb, c2);
            grace_sb_push_mem(sb, ")!important;", 12);
        }
    }
    if (m & NUI_SM(NUI_SB_COLOR)) {
        NuiColor c = nui_color_unpack(b->color);
        if (c.set) {
            grace_sb_push_mem(sb, "color:", 6);
            nui_ssr_push_color(sb, c);
            grace_sb_push_mem(sb, "!important;", 11);
        }
    }
    if (m & NUI_SM(NUI_SB_BORDER_COLOR)) {
        NuiColor c = nui_color_unpack(b->border_color);
        if (c.set) {
            grace_sb_push_mem(sb, "border-color:", 13);
            nui_ssr_push_color(sb, c);
            grace_sb_push_mem(sb, "!important;", 11);
        }
    }
    const char *bsides[4] = { "border-top:", "border-right:", "border-bottom:", "border-left:" };
    for (int s = 0; s < 4; s++) {
        if (m & NUI_SM(NUI_SB_BORDER_T + s)) {
            grace_sb_push_str(sb, bsides[s]);
            nui_ssr_push_num(sb, b->border_w[s], 2);
            grace_sb_push_mem(sb, "px solid ", 9);
            NuiColor bc = (m & NUI_SM(NUI_SB_BORDER_COLOR)) ? nui_color_unpack(b->border_color) : nui_hex_u32(dark_now ? 0x3a3a3a : 0xd4d4d8, 1.0f);
            nui_ssr_push_color(sb, bc);
            grace_sb_push_mem(sb, "!important;", 11);
        }
    }
    if (m & NUI_SM(NUI_SB_OPACITY)) {
        grace_sb_push_mem(sb, "opacity:", 8);
        nui_ssr_push_num(sb, b->opacity, 4);
        grace_sb_push_mem(sb, "!important;", 11);
    }
    if ((m & NUI_SM(NUI_SB_SCALE)) || (m & NUI_SM(NUI_SB_TRANSLATE)) || (m & NUI_SM(NUI_SB_ROTATE))) {
        grace_sb_push_mem(sb, "transform:", 10);
        int any = 0;
        if (m & NUI_SM(NUI_SB_TRANSLATE)) {
            grace_sb_push_mem(sb, "translate(", 10);
            nui_ssr_push_num(sb, b->translate_x, 2);
            grace_sb_push_mem(sb, "px,", 3);
            nui_ssr_push_num(sb, b->translate_y, 2);
            grace_sb_push_mem(sb, "px)", 3);
            any = 1;
        }
        if (m & NUI_SM(NUI_SB_SCALE)) {
            if (any) grace_sb_push_byte(sb, ' ');
            grace_sb_push_mem(sb, "scale(", 6);
            nui_ssr_push_num(sb, b->scale, 4);
            grace_sb_push_byte(sb, ')');
            any = 1;
        }
        if (m & NUI_SM(NUI_SB_ROTATE)) {
            if (any) grace_sb_push_byte(sb, ' ');
            grace_sb_push_mem(sb, "rotate(", 7);
            nui_ssr_push_num(sb, b->rotate_deg, 2);
            grace_sb_push_mem(sb, "deg)", 4);
        }
        grace_sb_push_mem(sb, "!important;", 11);
    }
}

static int nui_ssr_register_class(NuiSsrCssTable *tbl, const char *base_decls, const NuiStyleSpec *spec, int dark_now) {
    if (!tbl) return -1;
    const char *bs = base_decls ? base_decls : "";
    char *hs = NULL, *as = NULL, *fs = NULL;

    if (spec) {
        NuiStyleBase hov, act, foc;
        memset(&hov, 0, sizeof(hov));
        memset(&act, 0, sizeof(act));
        memset(&foc, 0, sizeof(foc));
        if (spec->states[NUI_ST_HOVER]) nui_style_base_merge(&hov, spec->states[NUI_ST_HOVER]);
        if (dark_now && spec->states[NUI_ST_DARK_HOVER]) nui_style_base_merge(&hov, spec->states[NUI_ST_DARK_HOVER]);
        if (!dark_now && spec->states[NUI_ST_LIGHT_HOVER]) nui_style_base_merge(&hov, spec->states[NUI_ST_LIGHT_HOVER]);

        if (spec->states[NUI_ST_ACTIVE]) nui_style_base_merge(&act, spec->states[NUI_ST_ACTIVE]);
        if (dark_now && spec->states[NUI_ST_DARK_ACTIVE]) nui_style_base_merge(&act, spec->states[NUI_ST_DARK_ACTIVE]);
        if (!dark_now && spec->states[NUI_ST_LIGHT_ACTIVE]) nui_style_base_merge(&act, spec->states[NUI_ST_LIGHT_ACTIVE]);

        if (spec->states[NUI_ST_FOCUS]) nui_style_base_merge(&foc, spec->states[NUI_ST_FOCUS]);
        if (dark_now && spec->states[NUI_ST_DARK_FOCUS]) nui_style_base_merge(&foc, spec->states[NUI_ST_DARK_FOCUS]);
        if (!dark_now && spec->states[NUI_ST_LIGHT_FOCUS]) nui_style_base_merge(&foc, spec->states[NUI_ST_LIGHT_FOCUS]);

        if (hov.mask != 0) { GraceStrBuilder *h_sb = grace_sb_with_capacity(96); nui_ssr_push_state_decls(h_sb, &hov, dark_now); hs = grace_html_into_str(h_sb); }
        if (act.mask != 0) { GraceStrBuilder *a_sb = grace_sb_with_capacity(96); nui_ssr_push_state_decls(a_sb, &act, dark_now); as = grace_html_into_str(a_sb); }
        if (foc.mask != 0) { GraceStrBuilder *f_sb = grace_sb_with_capacity(96); nui_ssr_push_state_decls(f_sb, &foc, dark_now); fs = grace_html_into_str(f_sb); }
    }
    if (!hs) hs = nui_strdup("");
    if (!as) as = nui_strdup("");
    if (!fs) fs = nui_strdup("");

    if (!bs[0] && !hs[0] && !as[0] && !fs[0]) {
        free(hs); free(as); free(fs);
        return -1;
    }

    GraceStrBuilder *k_sb = grace_sb_with_capacity(strlen(bs) + 128);
    grace_sb_push_str(k_sb, bs);
    grace_sb_push_byte(k_sb, '|');
    grace_sb_push_str(k_sb, hs);
    grace_sb_push_byte(k_sb, '|');
    grace_sb_push_str(k_sb, as);
    grace_sb_push_byte(k_sb, '|');
    grace_sb_push_str(k_sb, fs);
    char *key = grace_html_into_str(k_sb);

    for (int i = 0; i < tbl->len; i++) {
        if (strcmp(tbl->keys[i], key) == 0) {
            free(key); free(hs); free(as); free(fs);
            return i;
        }
    }

    if (tbl->len >= tbl->cap) {
        tbl->cap = tbl->cap ? tbl->cap * 2 : 32;
        tbl->keys = (char **)realloc(tbl->keys, (size_t)tbl->cap * sizeof(char *));
    }
    int idx = tbl->len++;
    tbl->keys[idx] = key;

    char cls[24];
    snprintf(cls, sizeof(cls), ".g%d", idx);
    if (bs[0]) { grace_sb_push_str(tbl->css, cls); grace_sb_push_byte(tbl->css, '{'); grace_sb_push_str(tbl->css, bs); grace_sb_push_byte(tbl->css, '}'); }
    if (hs[0]) { grace_sb_push_str(tbl->css, cls); grace_sb_push_mem(tbl->css, ":hover{", 7); grace_sb_push_str(tbl->css, hs); grace_sb_push_byte(tbl->css, '}'); }
    if (as[0]) { grace_sb_push_str(tbl->css, cls); grace_sb_push_mem(tbl->css, ":active{", 8); grace_sb_push_str(tbl->css, as); grace_sb_push_byte(tbl->css, '}'); }
    if (fs[0]) { grace_sb_push_str(tbl->css, cls); grace_sb_push_mem(tbl->css, ":focus{", 7); grace_sb_push_str(tbl->css, fs); grace_sb_push_byte(tbl->css, '}'); }

    free(hs); free(as); free(fs);
    return idx;
}

static int nui_color_eq(NuiColor a, NuiColor b) {
    if (a.set != b.set) return 0;
    if (!a.set) return 1;
    return nui_fabsd(a.r - b.r) < 0.002 && nui_fabsd(a.g - b.g) < 0.002 &&
           nui_fabsd(a.b - b.b) < 0.002 && nui_fabsd(a.a - b.a) < 0.002;
}

static void nui_ssr_push_clamp(GraceStrBuilder *sb, NuiClamp c) {
    grace_sb_push_mem(sb, "clamp(", 6);
    nui_ssr_push_num(sb, (double)c.lo, 2);
    grace_sb_push_mem(sb, "px,", 3);
    nui_ssr_push_num(sb, (double)c.vw, 3);
    grace_sb_push_mem(sb, "vw,", 3);
    nui_ssr_push_num(sb, (double)c.hi, 2);
    grace_sb_push_mem(sb, "px)", 3);
}

static int nui_is_fullpage_scroll(const NuiElem *el) {
    if (!el || el->kind != NUI_KIND_SCROLL) return 0;
    const NuiStyle *st = &el->style;
    if (st->sticky_set) return 0;
    if (st->w.kind == NUI_DIM_PX || st->h.kind == NUI_DIM_PX) return 0;
    return 1;
}

static int nui_is_shadow_page_webview(const NuiElem *el) {
    return (el && el->kind == NUI_KIND_WEBVIEW && el->html && strstr(el->html, "data-grace-shadow") != NULL) ? 1 : 0;
}

static void nui_ssr_write_inline_style(GraceStrBuilder *sb, const NuiElem *el, const NuiElem *parent, int dark_now) {
    const NuiStyle *st = &el->style;
    const NuiStyle *pst = parent ? &parent->style : NULL;

    if (st->display == NUI_DISPLAY_NONE) {
        grace_sb_push_mem(sb, "display:none;", 13);
        return;
    }

    int is_leaf_text = (el->kind == NUI_KIND_TEXT);
    int is_fullpage_sc = nui_is_fullpage_scroll(el);
    int is_shadow_wv = nui_is_shadow_page_webview(el);
    int is_block_widget = (el->kind == NUI_KIND_DIVIDER || el->kind == NUI_KIND_IMAGE ||
                           el->kind == NUI_KIND_INPUT || el->kind == NUI_KIND_TEXTAREA ||
                           el->kind == NUI_KIND_CANVAS || el->kind == NUI_KIND_WEBVIEW ||
                           el->kind == NUI_KIND_SLIDER || el->kind == NUI_KIND_PROGRESS ||
                           el->kind == NUI_KIND_SWITCH);

    /* Display & Layout */
    if (st->display == NUI_DISPLAY_GRID) {
        grace_sb_push_mem(sb, "display:grid;grid-template-columns:repeat(", 42);
        grace_sb_push_i64(sb, st->grid_cols > 0 ? st->grid_cols : 1);
        grace_sb_push_mem(sb, ",minmax(0,1fr));", 16);
    } else if (st->dir == NUI_DIR_STACK) {
        grace_sb_push_mem(sb, "display:grid;position:relative;", 31);
    } else if (is_leaf_text || is_block_widget) {
        grace_sb_push_mem(sb, "display:block;", 14);
        if (el->kind == NUI_KIND_SLIDER || el->kind == NUI_KIND_PROGRESS || el->kind == NUI_KIND_SWITCH) {
            grace_sb_push_mem(sb, "position:relative;", 18);
        }
    } else {
        grace_sb_push_mem(sb, "display:flex;", 13);
        if (st->dir == NUI_DIR_COL) grace_sb_push_mem(sb, "flex-direction:column;", 22);
        else grace_sb_push_mem(sb, "flex-direction:row;", 19);
        if (st->wrap) grace_sb_push_mem(sb, "flex-wrap:wrap;", 15);
        if (st->justify != NUI_JUSTIFY_START) {
            grace_sb_push_mem(sb, "justify-content:", 16);
            grace_sb_push_str(sb, nui_ssr_justify_css(st->justify));
            grace_sb_push_byte(sb, ';');
        }
        if (st->align_items != NUI_ALIGN_STRETCH) {
            grace_sb_push_mem(sb, "align-items:", 12);
            grace_sb_push_str(sb, nui_ssr_align_css(st->align_items));
            grace_sb_push_byte(sb, ';');
        }
    }

    if (st->align_self != NUI_ALIGN_AUTO) {
        grace_sb_push_mem(sb, "align-self:", 11);
        grace_sb_push_str(sb, nui_ssr_align_css(st->align_self));
        grace_sb_push_byte(sb, ';');
    }

    /* Gap */
    if (st->gap_clamp.set) {
        grace_sb_push_mem(sb, "gap:", 4);
        nui_ssr_push_clamp(sb, st->gap_clamp);
        grace_sb_push_byte(sb, ';');
    } else if (st->gap_x > 0.0 || st->gap_y > 0.0) {
        if (nui_fabsd(st->gap_x - st->gap_y) < 0.01) {
            grace_sb_push_mem(sb, "gap:", 4);
            nui_ssr_push_num(sb, st->gap_x, 2);
            grace_sb_push_mem(sb, "px;", 3);
        } else {
            grace_sb_push_mem(sb, "row-gap:", 8);
            nui_ssr_push_num(sb, st->gap_y, 2);
            grace_sb_push_mem(sb, "px;column-gap:", 14);
            nui_ssr_push_num(sb, st->gap_x, 2);
            grace_sb_push_mem(sb, "px;", 3);
        }
    }

    /* Positioning, Sticky & ZStack stacking */
    if (st->sticky_set) {
        grace_sb_push_mem(sb, "position:sticky;top:", 20);
        nui_ssr_push_num(sb, st->sticky_top, 2);
        grace_sb_push_mem(sb, "px;", 3);
        if (el->kind == NUI_KIND_SCROLL) {
            grace_sb_push_mem(sb, "height:calc(100vh - ", 20);
            nui_ssr_push_num(sb, st->sticky_top, 2);
            grace_sb_push_mem(sb, "px);align-self:flex-start;", 26);
        }
    } else if (st->position == NUI_POS_ABSOLUTE) {
        grace_sb_push_mem(sb, "position:absolute;", 18);
        if (st->has_top)    { grace_sb_push_mem(sb, "top:", 4);    nui_ssr_push_num(sb, st->top, 2);    grace_sb_push_mem(sb, "px;", 3); }
        if (st->has_right)  { grace_sb_push_mem(sb, "right:", 6);  nui_ssr_push_num(sb, st->right, 2);  grace_sb_push_mem(sb, "px;", 3); }
        if (st->has_bottom) { grace_sb_push_mem(sb, "bottom:", 7); nui_ssr_push_num(sb, st->bottom, 2); grace_sb_push_mem(sb, "px;", 3); }
        if (st->has_left)   { grace_sb_push_mem(sb, "left:", 5);   nui_ssr_push_num(sb, st->left, 2);   grace_sb_push_mem(sb, "px;", 3); }
    } else if (pst && pst->dir == NUI_DIR_STACK) {
        grace_sb_push_mem(sb, "grid-area:1/1;", 14);
    }
    if (st->z_index != 0) {
        grace_sb_push_mem(sb, "z-index:", 8);
        grace_sb_push_i64(sb, st->z_index);
        grace_sb_push_byte(sb, ';');
    }

    /* Flex item properties */
    if (is_fullpage_sc) {
        grace_sb_push_mem(sb, "flex:1 0 auto;", 14);
    } else if (st->flex_grow > 0.0) {
        if (st->flex_basis.kind == NUI_DIM_PX && nui_fabsd(st->flex_basis.val) < 0.01) {
            grace_sb_push_mem(sb, "flex:", 5);
            nui_ssr_push_num(sb, st->flex_grow, 2);
            grace_sb_push_byte(sb, ' ');
            nui_ssr_push_num(sb, st->flex_shrink, 2);
            grace_sb_push_mem(sb, " 0%;", 4);
        } else {
            grace_sb_push_mem(sb, "flex-grow:", 10);
            nui_ssr_push_num(sb, st->flex_grow, 2);
            grace_sb_push_byte(sb, ';');
            if (nui_fabsd(st->flex_shrink - 1.0) > 0.01) {
                grace_sb_push_mem(sb, "flex-shrink:", 12);
                nui_ssr_push_num(sb, st->flex_shrink, 2);
                grace_sb_push_byte(sb, ';');
            }
        }
        if (pst && pst->dir == NUI_DIR_ROW) grace_sb_push_mem(sb, "min-width:0;", 12);
        else grace_sb_push_mem(sb, "min-height:0;", 13);
    } else if (parent && parent->kind == NUI_KIND_SCROLL && !nui_is_fullpage_scroll(parent)) {
        grace_sb_push_mem(sb, "flex-shrink:0;", 14);
    } else if (nui_fabsd(st->flex_shrink - 1.0) > 0.01) {
        grace_sb_push_mem(sb, "flex-shrink:", 12);
        nui_ssr_push_num(sb, st->flex_shrink, 2);
        grace_sb_push_byte(sb, ';');
    }

    /* Sizing */
    nui_ssr_push_dim(sb, "width", st->w);
    if (!parent && st->h.kind == NUI_DIM_PCT && st->h.val >= 99.9) {
        grace_sb_push_mem(sb, "min-height:100vh;", 17);
    } else if (st->sticky_set && el->kind == NUI_KIND_SCROLL) {
        /* height already set to calc(100vh - sticky_top) above */
    } else if (is_shadow_wv && st->h.kind == NUI_DIM_PCT && st->h.val >= 99.9) {
        /* full-page shadow editorial WebView flows to natural document height */
    } else {
        nui_ssr_push_dim(sb, "height", st->h);
    }
    nui_ssr_push_dim(sb, "min-width", st->min_w);
    nui_ssr_push_dim(sb, "max-width", st->max_w);
    if (!is_fullpage_sc) nui_ssr_push_dim(sb, "min-height", st->min_h);
    nui_ssr_push_dim(sb, "max-height", st->max_h);

    /* Overflow */
    if (el->kind == NUI_KIND_SCROLL) {
        if (!is_fullpage_sc) {
            grace_sb_push_mem(sb, "overflow-x:", 11);
            grace_sb_push_str(sb, st->overflow_x == NUI_OVERFLOW_SCROLL ? "auto;" : "hidden;");
            grace_sb_push_mem(sb, "overflow-y:auto;", 16);
        }
    } else if (el->kind == NUI_KIND_WEBVIEW) {
        if (!is_shadow_wv) {
            grace_sb_push_mem(sb, "overflow-x:hidden;overflow-y:auto;", 34);
        }
    } else if (el->kind == NUI_KIND_PROGRESS) {
        grace_sb_push_mem(sb, "overflow:hidden;", 16);
    } else {
        if (st->overflow_x == NUI_OVERFLOW_HIDDEN && st->overflow_y == NUI_OVERFLOW_HIDDEN) {
            grace_sb_push_mem(sb, "overflow:hidden;", 16);
        } else {
            if (st->overflow_x == NUI_OVERFLOW_HIDDEN) grace_sb_push_mem(sb, "overflow-x:hidden;", 18);
            else if (st->overflow_x == NUI_OVERFLOW_SCROLL) grace_sb_push_mem(sb, "overflow-x:auto;max-width:100%;min-width:0;", 43);
            if (st->overflow_y == NUI_OVERFLOW_HIDDEN) grace_sb_push_mem(sb, "overflow-y:hidden;", 18);
            else if (st->overflow_y == NUI_OVERFLOW_SCROLL) grace_sb_push_mem(sb, "overflow-y:auto;", 16);
        }
    }

    /* Padding & Margin */
    if (st->px_clamp.set || st->pt_clamp.set || st->pb_clamp.set) {
        if (st->pt_clamp.set) { grace_sb_push_mem(sb, "padding-top:", 12); nui_ssr_push_clamp(sb, st->pt_clamp); grace_sb_push_byte(sb, ';'); }
        else if (st->pad[0] != 0.0) { grace_sb_push_mem(sb, "padding-top:", 12); nui_ssr_push_num(sb, st->pad[0], 2); grace_sb_push_mem(sb, "px;", 3); }
        if (st->px_clamp.set) { grace_sb_push_mem(sb, "padding-right:", 14); nui_ssr_push_clamp(sb, st->px_clamp); grace_sb_push_byte(sb, ';'); }
        else if (st->pad[1] != 0.0) { grace_sb_push_mem(sb, "padding-right:", 14); nui_ssr_push_num(sb, st->pad[1], 2); grace_sb_push_mem(sb, "px;", 3); }
        if (st->pb_clamp.set) { grace_sb_push_mem(sb, "padding-bottom:", 15); nui_ssr_push_clamp(sb, st->pb_clamp); grace_sb_push_byte(sb, ';'); }
        else if (st->pad[2] != 0.0) { grace_sb_push_mem(sb, "padding-bottom:", 15); nui_ssr_push_num(sb, st->pad[2], 2); grace_sb_push_mem(sb, "px;", 3); }
        if (st->px_clamp.set) { grace_sb_push_mem(sb, "padding-left:", 13); nui_ssr_push_clamp(sb, st->px_clamp); grace_sb_push_byte(sb, ';'); }
        else if (st->pad[3] != 0.0) { grace_sb_push_mem(sb, "padding-left:", 13); nui_ssr_push_num(sb, st->pad[3], 2); grace_sb_push_mem(sb, "px;", 3); }
    } else if (st->pad[0] != 0.0 || st->pad[1] != 0.0 || st->pad[2] != 0.0 || st->pad[3] != 0.0) {
        grace_sb_push_mem(sb, "padding:", 8);
        nui_ssr_push_num(sb, st->pad[0], 2); grace_sb_push_mem(sb, "px ", 3);
        nui_ssr_push_num(sb, st->pad[1], 2); grace_sb_push_mem(sb, "px ", 3);
        nui_ssr_push_num(sb, st->pad[2], 2); grace_sb_push_mem(sb, "px ", 3);
        nui_ssr_push_num(sb, st->pad[3], 2); grace_sb_push_mem(sb, "px;", 3);
    }
    if (st->ml_em_set) {
        if (st->margin[0] != 0.0) { grace_sb_push_mem(sb, "margin-top:", 11); nui_ssr_push_num(sb, st->margin[0], 2); grace_sb_push_mem(sb, "px;", 3); }
        if (st->margin[1] != 0.0) { grace_sb_push_mem(sb, "margin-right:", 13); nui_ssr_push_num(sb, st->margin[1], 2); grace_sb_push_mem(sb, "px;", 3); }
        if (st->margin[2] != 0.0) { grace_sb_push_mem(sb, "margin-bottom:", 14); nui_ssr_push_num(sb, st->margin[2], 2); grace_sb_push_mem(sb, "px;", 3); }
        grace_sb_push_mem(sb, "margin-left:", 12); nui_ssr_push_num(sb, st->ml_em, 4); grace_sb_push_mem(sb, "em;", 3);
    } else if (st->margin[0] != 0.0 || st->margin[1] != 0.0 || st->margin[2] != 0.0 || st->margin[3] != 0.0) {
        grace_sb_push_mem(sb, "margin:", 7);
        nui_ssr_push_num(sb, st->margin[0], 2); grace_sb_push_mem(sb, "px ", 3);
        nui_ssr_push_num(sb, st->margin[1], 2); grace_sb_push_mem(sb, "px ", 3);
        nui_ssr_push_num(sb, st->margin[2], 2); grace_sb_push_mem(sb, "px ", 3);
        nui_ssr_push_num(sb, st->margin[3], 2); grace_sb_push_mem(sb, "px;", 3);
    }

    /* Background & Gradient */
    if (el->kind != NUI_KIND_SWITCH && el->kind != NUI_KIND_CHECKBOX && el->kind != NUI_KIND_SLIDER &&
        el->kind != NUI_KIND_CANVAS && el->kind != NUI_KIND_IMAGE) {
        if (st->has_grad) {
            grace_sb_push_mem(sb, "background:linear-gradient(", 27);
            nui_ssr_push_num(sb, st->grad_angle, 2);
            grace_sb_push_mem(sb, "deg,", 4);
            nui_ssr_push_color(sb, st->grad_from);
            grace_sb_push_byte(sb, ',');
            nui_ssr_push_color(sb, st->grad_to);
            grace_sb_push_mem(sb, ");", 2);
        } else if (st->bg.set && st->bg.a > 0.001f) {
            grace_sb_push_mem(sb, "background:", 11);
            nui_ssr_push_color(sb, st->bg);
            grace_sb_push_byte(sb, ';');
        }
    }

    /* Borders */
    if (el->kind != NUI_KIND_CHECKBOX && el->kind != NUI_KIND_SWITCH && el->kind != NUI_KIND_SLIDER && el->kind != NUI_KIND_DIVIDER) {
        if (st->border_w[0] > 0.0 || st->border_w[1] > 0.0 || st->border_w[2] > 0.0 || st->border_w[3] > 0.0) {
            NuiColor bc = st->border_color.set ? st->border_color : nui_hex_u32(dark_now ? 0x27272a : 0xe4e4e7, 1.0f);
            if (nui_fabsd(st->border_w[0] - st->border_w[1]) < 0.01 &&
                nui_fabsd(st->border_w[0] - st->border_w[2]) < 0.01 &&
                nui_fabsd(st->border_w[0] - st->border_w[3]) < 0.01) {
                grace_sb_push_mem(sb, "border:", 7);
                nui_ssr_push_num(sb, st->border_w[0], 2);
                grace_sb_push_mem(sb, "px solid ", 9);
                nui_ssr_push_color(sb, bc);
                grace_sb_push_byte(sb, ';');
            } else {
                const char *bn[4] = { "border-top:", "border-right:", "border-bottom:", "border-left:" };
                for (int s = 0; s < 4; s++) {
                    if (st->border_w[s] > 0.0) {
                        grace_sb_push_str(sb, bn[s]);
                        nui_ssr_push_num(sb, st->border_w[s], 2);
                        grace_sb_push_mem(sb, "px solid ", 9);
                        nui_ssr_push_color(sb, bc);
                        grace_sb_push_byte(sb, ';');
                    }
                }
            }
        }
    }

    /* Border Radius */
    if (st->radius_full) {
        grace_sb_push_mem(sb, "border-radius:9999px;", 21);
    } else if (st->radius > 0.0) {
        grace_sb_push_mem(sb, "border-radius:", 14);
        nui_ssr_push_num(sb, st->radius, 2);
        grace_sb_push_mem(sb, "px;", 3);
    }

    /* Shadow */
    if (st->has_shadow && st->shadow_color.a > 0.001f) {
        grace_sb_push_mem(sb, "box-shadow:", 11);
        nui_ssr_push_num(sb, st->shadow_x, 2); grace_sb_push_mem(sb, "px ", 3);
        nui_ssr_push_num(sb, st->shadow_y, 2); grace_sb_push_mem(sb, "px ", 3);
        nui_ssr_push_num(sb, st->shadow_blur, 2); grace_sb_push_mem(sb, "px ", 3);
        nui_ssr_push_color(sb, st->shadow_color);
        grace_sb_push_byte(sb, ';');
    }

    /* Typography (emit when different from parent or on root / text-bearing controls) */
    int emit_typo = (!pst || el->kind == NUI_KIND_TEXT || el->kind == NUI_KIND_BUTTON ||
                     el->kind == NUI_KIND_LINK || el->kind == NUI_KIND_INPUT || el->kind == NUI_KIND_TEXTAREA);
    if (st->color.set && (!pst || !nui_color_eq(st->color, pst->color))) {
        grace_sb_push_mem(sb, "color:", 6);
        nui_ssr_push_color(sb, st->color);
        grace_sb_push_byte(sb, ';');
    }
    if (st->fs_clamp.set) {
        grace_sb_push_mem(sb, "font-size:", 10);
        nui_ssr_push_clamp(sb, st->fs_clamp);
        grace_sb_push_byte(sb, ';');
    } else if ((emit_typo && (!pst || nui_fabsd(st->font_size - pst->font_size) > 0.01)) || st->font_size_set) {
        grace_sb_push_mem(sb, "font-size:", 10);
        nui_ssr_push_num(sb, st->font_size, 2);
        grace_sb_push_mem(sb, "px;", 3);
    }
    if ((emit_typo && (!pst || st->font_weight != pst->font_weight)) || st->font_weight_set) {
        grace_sb_push_mem(sb, "font-weight:", 12);
        grace_sb_push_i64(sb, st->font_weight > 0 ? st->font_weight : 400);
        grace_sb_push_byte(sb, ';');
    }
    if (!pst || st->font_mono != pst->font_mono || st->font_mono_set) {
        if (st->font_mono) grace_sb_push_mem(sb, "font-family:var(--g-mono);", 26);
        else if (pst && pst->font_mono) grace_sb_push_mem(sb, "font-family:var(--g-sans);", 26);
    }
    if (st->letter_spacing_set && nui_fabsd(st->letter_spacing) > 0.0001) {
        grace_sb_push_mem(sb, "letter-spacing:", 15);
        nui_ssr_push_num(sb, st->letter_spacing, 4);
        grace_sb_push_mem(sb, "em;", 3);
    }
    if (st->line_height_set && st->line_height > 0.0) {
        grace_sb_push_mem(sb, "line-height:", 12);
        nui_ssr_push_num(sb, st->line_height, 4);
        grace_sb_push_byte(sb, ';');
    } else if (is_leaf_text) {
        double lh = st->font_size >= 48.0 ? 1.04 : 1.35;
        grace_sb_push_mem(sb, "line-height:", 12);
        nui_ssr_push_num(sb, lh, 2);
        grace_sb_push_byte(sb, ';');
    }
    if (st->text_align_set || (is_leaf_text && st->text_align != NUI_TEXT_LEFT)) {
        grace_sb_push_mem(sb, "text-align:", 11);
        grace_sb_push_str(sb, st->text_align == NUI_TEXT_CENTER ? "center;" : (st->text_align == NUI_TEXT_RIGHT ? "right;" : "left;"));
    }
    if (st->truncate) {
        grace_sb_push_mem(sb, "white-space:nowrap;overflow:hidden;text-overflow:ellipsis;", 58);
    } else if (is_leaf_text) {
        if (pst && pst->dir == NUI_DIR_ROW && st->flex_shrink < 0.01 && st->w.kind == NUI_DIM_AUTO) {
            grace_sb_push_mem(sb, "white-space:pre;", 16);
        } else {
            grace_sb_push_mem(sb, "white-space:pre-wrap;word-break:break-word;", 43);
        }
    }

    /* Opacity, Transforms, Cursor, Pointer-Events */
    if (st->opacity < 0.999) {
        grace_sb_push_mem(sb, "opacity:", 8);
        nui_ssr_push_num(sb, st->opacity, 4);
        grace_sb_push_byte(sb, ';');
    }
    if (nui_fabsd(st->scale - 1.0) > 0.001 || nui_fabsd(st->translate_x) > 0.01 ||
        nui_fabsd(st->translate_y) > 0.01 || nui_fabsd(st->rotate_deg) > 0.01) {
        grace_sb_push_mem(sb, "transform:translate(", 20);
        nui_ssr_push_num(sb, st->translate_x, 2);
        grace_sb_push_mem(sb, "px,", 3);
        nui_ssr_push_num(sb, st->translate_y, 2);
        grace_sb_push_mem(sb, "px) scale(", 10);
        nui_ssr_push_num(sb, st->scale, 4);
        grace_sb_push_mem(sb, ") rotate(", 9);
        nui_ssr_push_num(sb, st->rotate_deg, 2);
        grace_sb_push_mem(sb, "deg);", 5);
    }
    if (st->transition_ms > 0.0) {
        grace_sb_push_mem(sb, "transition:color .14s,background .14s,border-color .14s,transform .14s,opacity .14s;", 84);
    }
    if (el->disabled) grace_sb_push_mem(sb, "cursor:not-allowed;", 19);
    else if (st->cursor_pointer) grace_sb_push_mem(sb, "cursor:pointer;", 15);
    if (st->pointer_none) grace_sb_push_mem(sb, "pointer-events:none;", 20);
}

static void nui_ssr_write_canvas_svg(GraceStrBuilder *sb, NuiSsrCssTable *css, NuiElem *el, int *grad_seq, int dark_now) {
    nui_record_canvas(el);
    double w = el->canvas.width > 1.0 ? el->canvas.width : (el->w > 1.0 ? el->w : 600.0);
    double h = el->canvas.height > 1.0 ? el->canvas.height : (el->h > 1.0 ? el->h : 200.0);
    GraceStrBuilder *st_sb = grace_sb_with_capacity(64);
    grace_sb_push_mem(st_sb, "display:block;width:100%;height:", 32);
    nui_ssr_push_num(st_sb, h, 2);
    grace_sb_push_mem(st_sb, "px;", 3);
    char *st_str = grace_html_into_str(st_sb);
    int cls_id = nui_ssr_register_class(css, st_str, NULL, dark_now);
    free(st_str);
    grace_sb_push_mem(sb, "<svg", 4);
    if (el->id && el->id[0]) {
        grace_sb_push_mem(sb, " id=\"", 5);
        grace_sb_push_escaped_html(sb, el->id, strlen(el->id));
        grace_sb_push_byte(sb, '"');
    }
    if (cls_id >= 0) {
        char cb[24];
        snprintf(cb, sizeof(cb), " class=\"g%d\"", cls_id);
        grace_sb_push_str(sb, cb);
    }
    grace_sb_push_mem(sb, " viewBox=\"0 0 ", 14);
    nui_ssr_push_num(sb, w, 2);
    grace_sb_push_byte(sb, ' ');
    nui_ssr_push_num(sb, h, 2);
    grace_sb_push_mem(sb, "\" width=\"100%\" height=\"", 23);
    nui_ssr_push_num(sb, h, 2);
    grace_sb_push_mem(sb, "\" preserveAspectRatio=\"xMidYMid meet\">", 38);

    GraceStrBuilder *path_sb = grace_sb_with_capacity(64);
    int g_depth = 0;

    for (int i = 0; i < el->canvas.cmd_len; i++) {
        const NuiCanvasCmd *c = &el->canvas.cmds[i];
        switch (c->op) {
            case NUI_COP_CLEAR:
                grace_sb_push_mem(sb, "<rect width=\"100%\" height=\"100%\" fill=\"", 39);
                nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\"/>", 3);
                break;
            case NUI_COP_FILL_RECT:
                grace_sb_push_mem(sb, "<rect x=\"", 9); nui_ssr_push_num(sb, c->a, 2);
                grace_sb_push_mem(sb, "\" y=\"", 5); nui_ssr_push_num(sb, c->b, 2);
                grace_sb_push_mem(sb, "\" width=\"", 9); nui_ssr_push_num(sb, c->c, 2);
                grace_sb_push_mem(sb, "\" height=\"", 10); nui_ssr_push_num(sb, c->d, 2);
                grace_sb_push_mem(sb, "\" fill=\"", 8); nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\"/>", 3);
                break;
            case NUI_COP_STROKE_RECT:
                grace_sb_push_mem(sb, "<rect x=\"", 9); nui_ssr_push_num(sb, c->a, 2);
                grace_sb_push_mem(sb, "\" y=\"", 5); nui_ssr_push_num(sb, c->b, 2);
                grace_sb_push_mem(sb, "\" width=\"", 9); nui_ssr_push_num(sb, c->c, 2);
                grace_sb_push_mem(sb, "\" height=\"", 10); nui_ssr_push_num(sb, c->d, 2);
                grace_sb_push_mem(sb, "\" fill=\"none\" stroke=\"", 22); nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\" stroke-width=\"", 16); nui_ssr_push_num(sb, c->e, 2);
                grace_sb_push_mem(sb, "\"/>", 3);
                break;
            case NUI_COP_FILL_RRECT:
                grace_sb_push_mem(sb, "<rect x=\"", 9); nui_ssr_push_num(sb, c->a, 2);
                grace_sb_push_mem(sb, "\" y=\"", 5); nui_ssr_push_num(sb, c->b, 2);
                grace_sb_push_mem(sb, "\" width=\"", 9); nui_ssr_push_num(sb, c->c, 2);
                grace_sb_push_mem(sb, "\" height=\"", 10); nui_ssr_push_num(sb, c->d, 2);
                grace_sb_push_mem(sb, "\" rx=\"", 6); nui_ssr_push_num(sb, c->e, 2);
                grace_sb_push_mem(sb, "\" fill=\"", 8); nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\"/>", 3);
                break;
            case NUI_COP_STROKE_RRECT:
                grace_sb_push_mem(sb, "<rect x=\"", 9); nui_ssr_push_num(sb, c->a, 2);
                grace_sb_push_mem(sb, "\" y=\"", 5); nui_ssr_push_num(sb, c->b, 2);
                grace_sb_push_mem(sb, "\" width=\"", 9); nui_ssr_push_num(sb, c->c, 2);
                grace_sb_push_mem(sb, "\" height=\"", 10); nui_ssr_push_num(sb, c->d, 2);
                grace_sb_push_mem(sb, "\" rx=\"", 6); nui_ssr_push_num(sb, c->e, 2);
                grace_sb_push_mem(sb, "\" fill=\"none\" stroke=\"", 22); nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\" stroke-width=\"", 16); nui_ssr_push_num(sb, c->f, 2);
                grace_sb_push_mem(sb, "\"/>", 3);
                break;
            case NUI_COP_FILL_CIRCLE:
                grace_sb_push_mem(sb, "<circle cx=\"", 12); nui_ssr_push_num(sb, c->a, 2);
                grace_sb_push_mem(sb, "\" cy=\"", 6); nui_ssr_push_num(sb, c->b, 2);
                grace_sb_push_mem(sb, "\" r=\"", 5); nui_ssr_push_num(sb, nui_fmaxd(0.0, c->c), 2);
                grace_sb_push_mem(sb, "\" fill=\"", 8); nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\"/>", 3);
                break;
            case NUI_COP_STROKE_CIRCLE:
                grace_sb_push_mem(sb, "<circle cx=\"", 12); nui_ssr_push_num(sb, c->a, 2);
                grace_sb_push_mem(sb, "\" cy=\"", 6); nui_ssr_push_num(sb, c->b, 2);
                grace_sb_push_mem(sb, "\" r=\"", 5); nui_ssr_push_num(sb, nui_fmaxd(0.0, c->c), 2);
                grace_sb_push_mem(sb, "\" fill=\"none\" stroke=\"", 22); nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\" stroke-width=\"", 16); nui_ssr_push_num(sb, c->d, 2);
                grace_sb_push_mem(sb, "\"/>", 3);
                break;
            case NUI_COP_LINE:
                grace_sb_push_mem(sb, "<line x1=\"", 10); nui_ssr_push_num(sb, c->a, 2);
                grace_sb_push_mem(sb, "\" y1=\"", 6); nui_ssr_push_num(sb, c->b, 2);
                grace_sb_push_mem(sb, "\" x2=\"", 6); nui_ssr_push_num(sb, c->c, 2);
                grace_sb_push_mem(sb, "\" y2=\"", 6); nui_ssr_push_num(sb, c->d, 2);
                grace_sb_push_mem(sb, "\" stroke=\"", 10); nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\" stroke-width=\"", 16); nui_ssr_push_num(sb, c->e, 2);
                grace_sb_push_mem(sb, "\"/>", 3);
                break;
            case NUI_COP_FILL_GRAD_RECT: {
                int gid = (*grad_seq)++;
                grace_sb_push_mem(sb, "<defs><linearGradient id=\"gr", 28);
                grace_sb_push_i64(sb, gid);
                grace_sb_push_mem(sb, "\"><stop offset=\"0%\" stop-color=\"", 32);
                nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\"/><stop offset=\"100%\" stop-color=\"", 35);
                nui_ssr_push_color(sb, c->col2);
                grace_sb_push_mem(sb, "\"/></linearGradient></defs><rect x=\"", 36);
                nui_ssr_push_num(sb, c->a, 2);
                grace_sb_push_mem(sb, "\" y=\"", 5); nui_ssr_push_num(sb, c->b, 2);
                grace_sb_push_mem(sb, "\" width=\"", 9); nui_ssr_push_num(sb, c->c, 2);
                grace_sb_push_mem(sb, "\" height=\"", 10); nui_ssr_push_num(sb, c->d, 2);
                grace_sb_push_mem(sb, "\" rx=\"", 6); nui_ssr_push_num(sb, c->e, 2);
                grace_sb_push_mem(sb, "\" fill=\"url(#gr", 15);
                grace_sb_push_i64(sb, gid);
                grace_sb_push_mem(sb, ")\"/>", 4);
                break;
            }
            case NUI_COP_FILL_TEXT: {
                int flags = (int)llround(c->d);
                int is_mono = (flags & 1) != 0;
                int is_right = (flags & 2) != 0;
                grace_sb_push_mem(sb, "<text x=\"", 9); nui_ssr_push_num(sb, c->a, 2);
                grace_sb_push_mem(sb, "\" y=\"", 5); nui_ssr_push_num(sb, c->b, 2);
                grace_sb_push_mem(sb, "\" fill=\"", 8); nui_ssr_push_color(sb, c->col1);
                grace_sb_push_mem(sb, "\" font-size=\"", 13); nui_ssr_push_num(sb, c->c, 2);
                grace_sb_push_mem(sb, "\" font-weight=\"", 15);
                grace_sb_push_str(sb, is_mono ? (is_right ? "700" : "600") : "500");
                grace_sb_push_mem(sb, "\" font-family=\"", 15);
                grace_sb_push_str(sb, is_mono ? "var(--g-mono)" : "var(--g-sans)");
                if (is_right) grace_sb_push_mem(sb, "\" text-anchor=\"end", 18);
                grace_sb_push_mem(sb, "\" dominant-baseline=\"hanging\">", 30);
                if (c->text) grace_sb_push_escaped_html(sb, c->text, strlen(c->text));
                grace_sb_push_mem(sb, "</text>", 7);
                break;
            }
            case NUI_COP_BEGIN_PATH: grace_sb_clear(path_sb); break;
            case NUI_COP_MOVE_TO:
                grace_sb_push_mem(path_sb, "M", 1); nui_ssr_push_num(path_sb, c->a, 2);
                grace_sb_push_byte(path_sb, ' '); nui_ssr_push_num(path_sb, c->b, 2);
                grace_sb_push_byte(path_sb, ' ');
                break;
            case NUI_COP_LINE_TO:
                grace_sb_push_mem(path_sb, "L", 1); nui_ssr_push_num(path_sb, c->a, 2);
                grace_sb_push_byte(path_sb, ' '); nui_ssr_push_num(path_sb, c->b, 2);
                grace_sb_push_byte(path_sb, ' ');
                break;
            case NUI_COP_CLOSE_PATH: grace_sb_push_mem(path_sb, "Z ", 2); break;
            case NUI_COP_FILL_PATH:
                if (path_sb->len > 0) {
                    grace_sb_push_mem(sb, "<path d=\"", 9);
                    grace_sb_push_mem(sb, (const char *)path_sb->data, (size_t)path_sb->len);
                    grace_sb_push_mem(sb, "\" fill=\"", 8);
                    nui_ssr_push_color(sb, c->col1);
                    grace_sb_push_mem(sb, "\"/>", 3);
                }
                break;
            case NUI_COP_STROKE_PATH:
                if (path_sb->len > 0) {
                    grace_sb_push_mem(sb, "<path d=\"", 9);
                    grace_sb_push_mem(sb, (const char *)path_sb->data, (size_t)path_sb->len);
                    grace_sb_push_mem(sb, "\" fill=\"none\" stroke=\"", 22);
                    nui_ssr_push_color(sb, c->col1);
                    grace_sb_push_mem(sb, "\" stroke-width=\"", 16);
                    nui_ssr_push_num(sb, c->a, 2);
                    grace_sb_push_mem(sb, "\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>", 50);
                }
                break;
            case NUI_COP_SAVE:
                grace_sb_push_mem(sb, "<g>", 3);
                g_depth++;
                break;
            case NUI_COP_RESTORE:
                if (g_depth > 0) { grace_sb_push_mem(sb, "</g>", 4); g_depth--; }
                break;
            case NUI_COP_TRANSLATE:
                grace_sb_push_mem(sb, "<g transform=\"translate(", 24);
                nui_ssr_push_num(sb, c->a, 2); grace_sb_push_byte(sb, ',');
                nui_ssr_push_num(sb, c->b, 2); grace_sb_push_mem(sb, ")\">", 3);
                g_depth++;
                break;
            case NUI_COP_SCALE:
                grace_sb_push_mem(sb, "<g transform=\"scale(", 20);
                nui_ssr_push_num(sb, c->a, 4); grace_sb_push_byte(sb, ',');
                nui_ssr_push_num(sb, c->b, 4); grace_sb_push_mem(sb, ")\">", 3);
                g_depth++;
                break;
            case NUI_COP_ROTATE:
                grace_sb_push_mem(sb, "<g transform=\"rotate(", 21);
                nui_ssr_push_num(sb, c->a * (180.0 / 3.14159265358979323846), 2);
                grace_sb_push_mem(sb, ")\">", 3);
                g_depth++;
                break;
        }
    }
    while (g_depth-- > 0) grace_sb_push_mem(sb, "</g>", 4);
    grace_sb_free(path_sb);
    grace_sb_push_mem(sb, "</svg>", 6);
}

static int nui_is_css_ident_ch(char c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-';
}

static void nui_ssr_rewrite_shadow_css(GraceStrBuilder *sb, const char *css, size_t len) {
    size_t i = 0;
    while (i < len) {
        if (i + 5 <= len && memcmp(css + i, ":root", 5) == 0 && (i + 5 == len || !nui_is_css_ident_ch(css[i + 5]))) {
            grace_sb_push_mem(sb, ":host", 5);
            i += 5;
            continue;
        }
        int prev_boundary = (i == 0 || css[i - 1] == '}' || css[i - 1] == ',' || css[i - 1] == ';' ||
                             css[i - 1] == ' ' || css[i - 1] == '\n' || css[i - 1] == '\t');
        if (prev_boundary && i + 4 <= len &&
            (memcmp(css + i, "html", 4) == 0 || memcmp(css + i, "body", 4) == 0)) {
            char nxt = (i + 4 < len) ? css[i + 4] : '\0';
            if (nxt == '{' || nxt == ',' || nxt == ' ' || nxt == '\t' || nxt == '\n') {
                grace_sb_push_mem(sb, ".grace-wv-body", 14);
                i += 4;
                continue;
            }
        }
        grace_sb_push_byte(sb, css[i++]);
    }
}

static const char *nui_ci_strstr(const char *hay, const char *needle) {
    if (!hay || !needle || !needle[0]) return hay;
    size_t nlen = strlen(needle);
    for (const char *p = hay; *p; p++) {
        size_t i = 0;
        while (i < nlen && p[i]) {
            char a = p[i], b = needle[i];
            if (a >= 'A' && a <= 'Z') a += 32;
            if (b >= 'A' && b <= 'Z') b += 32;
            if (a != b) break;
            i++;
        }
        if (i == nlen) return p;
    }
    return NULL;
}

static void nui_ssr_write_webview(GraceStrBuilder *sb, NuiSsrCssTable *css, const NuiElem *el, const NuiElem *parent, int dark_now) {
    if ((!el->html || !el->html[0]) && el->url && el->url[0]) {
        GraceStrBuilder *st_sb = grace_sb_with_capacity(128);
        grace_sb_push_mem(st_sb, "border:0;", 9);
        nui_ssr_write_inline_style(st_sb, el, parent, dark_now);
        char *st_str = grace_html_into_str(st_sb);
        int cls_id = nui_ssr_register_class(css, st_str, NULL, dark_now);
        free(st_str);
        grace_sb_push_mem(sb, "<iframe", 7);
        if (el->id && el->id[0]) {
            grace_sb_push_mem(sb, " id=\"", 5);
            grace_sb_push_escaped_html(sb, el->id, strlen(el->id));
            grace_sb_push_byte(sb, '"');
        }
        if (cls_id >= 0) {
            char cb[24];
            snprintf(cb, sizeof(cb), " class=\"g%d\"", cls_id);
            grace_sb_push_str(sb, cb);
        }
        grace_sb_push_mem(sb, " src=\"", 6);
        grace_sb_push_escaped_html(sb, el->url, strlen(el->url));
        grace_sb_push_mem(sb, "\"></iframe>", 11);
        return;
    }

    /* Declarative Shadow DOM: 100% CSS-isolated, unescaped semantic HTML5, zero JS required! */
    int shadow_page = nui_is_shadow_page_webview(el);
    GraceStrBuilder *wv_sb = grace_sb_with_capacity(128);
    if (!shadow_page) grace_sb_push_mem(wv_sb, "overflow-y:auto;", 16);
    nui_ssr_write_inline_style(wv_sb, el, parent, dark_now);
    char *wv_str = grace_html_into_str(wv_sb);
    int wv_cls = nui_ssr_register_class(css, wv_str, NULL, dark_now);
    free(wv_str);

    grace_sb_push_mem(sb, "<div", 4);
    if (el->id && el->id[0]) {
        grace_sb_push_mem(sb, " id=\"", 5);
        grace_sb_push_escaped_html(sb, el->id, strlen(el->id));
        grace_sb_push_byte(sb, '"');
    }
    if (wv_cls >= 0) {
        char cb[40];
        snprintf(cb, sizeof(cb), " class=\"grace-ssr-wv g%d\"", wv_cls);
        grace_sb_push_str(sb, cb);
    } else {
        grace_sb_push_mem(sb, " class=\"grace-ssr-wv\"", 21);
    }
    if (shadow_page) {
        grace_sb_push_mem(sb, "><template shadowrootmode=\"open\"><style>:host{display:block;min-width:0;box-sizing:border-box;}", 95);
    } else {
        grace_sb_push_mem(sb, "><template shadowrootmode=\"open\"><style>:host{display:block;overflow-y:auto;height:100%;min-height:0;box-sizing:border-box;}", 124);
    }

    const char *html = el->html ? el->html : "";
    const char *sp = html;
    while ((sp = nui_ci_strstr(sp, "<style")) != NULL) {
        const char *gt = strchr(sp, '>');
        if (!gt) break;
        const char *end = nui_ci_strstr(gt + 1, "</style>");
        if (!end) break;
        nui_ssr_rewrite_shadow_css(sb, gt + 1, (size_t)(end - (gt + 1)));
        sp = end + 8;
    }
    grace_sb_push_mem(sb, "</style><div class=\"grace-wv-body\">", 35);

    /* Extract <body> inner content (or full fragment), stripping <script> blocks for pure SSR */
    const char *body_start = html;
    const char *body_end = html + strlen(html);
    const char *btag = nui_ci_strstr(html, "<body");
    if (btag) {
        const char *gt = strchr(btag, '>');
        if (gt) body_start = gt + 1;
        const char *bend = nui_ci_strstr(body_start, "</body>");
        if (bend) body_end = bend;
    }

    const char *cur = body_start;
    while (cur < body_end) {
        const char *sc = nui_ci_strstr(cur, "<script");
        if (!sc || sc >= body_end) {
            grace_sb_push_mem(sb, cur, (size_t)(body_end - cur));
            break;
        }
        if (sc > cur) grace_sb_push_mem(sb, cur, (size_t)(sc - cur));
        const char *sc_end = nui_ci_strstr(sc, "</script>");
        if (!sc_end || sc_end >= body_end) break;
        cur = sc_end + 9;
    }

    grace_sb_push_mem(sb, "</div></template></div>", 23);
}

static const char *nui_ssr_html_tag(const NuiElem *el) {
    if (el->kind == NUI_KIND_LINK) return "a";
    if (el->kind == NUI_KIND_BUTTON) return "button";
    if (el->kind == NUI_KIND_INPUT) return "input";
    if (el->kind == NUI_KIND_TEXTAREA) return "textarea";
    if (el->kind == NUI_KIND_IMAGE) return "img";
    if (el->kind == NUI_KIND_DIVIDER) return "hr";
    if (el->kind == NUI_KIND_TEXT) {
        if (el->tag) {
            if (strcmp(el->tag, "H1") == 0) return "h1";
            if (strcmp(el->tag, "H2") == 0) return "h2";
            if (strcmp(el->tag, "H3") == 0) return "h3";
            if (strcmp(el->tag, "P") == 0) return "p";
            if (strcmp(el->tag, "Code") == 0) return "code";
            if (strcmp(el->tag, "Span") == 0) return "span";
        }
        return "div";
    }
    return "div";
}

/* Shared single-source-of-truth CSS generator used by BOTH SSR HTML and Live WebAssembly DOM! */
static void nui_web_elem_css_parts(
    const NuiElem *el, const NuiElem *parent, int dark_now,
    char **out_base, char **out_hover, char **out_active, char **out_focus
) {
    GraceStrBuilder *base_sb = grace_sb_with_capacity(160);
    if (el->kind == NUI_KIND_DIVIDER) {
        grace_sb_push_mem(base_sb, "border:0;margin:0;width:100%;", 29);
    } else if (el->kind == NUI_KIND_IMAGE) {
        grace_sb_push_mem(base_sb, "object-fit:cover;", 17);
    } else if (el->kind == NUI_KIND_SWITCH) {
        grace_sb_push_str(base_sb, el->checked ? "background:#6366f1;" : (dark_now ? "background:#3f3f46;" : "background:#d4d4d8;"));
    } else if (el->kind == NUI_KIND_CHECKBOX) {
        if (el->checked) grace_sb_push_mem(base_sb, "background:#6366f1;border:1.5px solid #6366f1;justify-content:center;align-items:center;", 88);
        else grace_sb_push_str(base_sb, dark_now ? "background:transparent;border:1.5px solid #52525b;justify-content:center;align-items:center;" : "background:transparent;border:1.5px solid #a1a1aa;justify-content:center;align-items:center;");
    } else if (el->kind == NUI_KIND_PROGRESS && !el->style.bg.set) {
        grace_sb_push_str(base_sb, dark_now ? "background:#27272a;" : "background:#e4e4e7;");
    } else if (el->kind == NUI_KIND_WEBVIEW) {
        if ((!el->html || !el->html[0]) && el->url && el->url[0]) {
            grace_sb_push_mem(base_sb, "border:0;", 9);
        } else if (!nui_is_shadow_page_webview(el)) {
            grace_sb_push_mem(base_sb, "overflow-y:auto;", 16);
        }
    }
    nui_ssr_write_inline_style(base_sb, el, parent, dark_now);
    *out_base = grace_html_into_str(base_sb);

    char *hs = NULL, *as = NULL, *fs = NULL;
    if (el->has_style_spec) {
        const NuiStyleSpec *spec = &el->style_spec;
        NuiStyleBase hov, act, foc;
        memset(&hov, 0, sizeof(hov));
        memset(&act, 0, sizeof(act));
        memset(&foc, 0, sizeof(foc));
        if (spec->states[NUI_ST_HOVER]) nui_style_base_merge(&hov, spec->states[NUI_ST_HOVER]);
        if (dark_now && spec->states[NUI_ST_DARK_HOVER]) nui_style_base_merge(&hov, spec->states[NUI_ST_DARK_HOVER]);
        if (!dark_now && spec->states[NUI_ST_LIGHT_HOVER]) nui_style_base_merge(&hov, spec->states[NUI_ST_LIGHT_HOVER]);
        if (spec->states[NUI_ST_ACTIVE]) nui_style_base_merge(&act, spec->states[NUI_ST_ACTIVE]);
        if (dark_now && spec->states[NUI_ST_DARK_ACTIVE]) nui_style_base_merge(&act, spec->states[NUI_ST_DARK_ACTIVE]);
        if (!dark_now && spec->states[NUI_ST_LIGHT_ACTIVE]) nui_style_base_merge(&act, spec->states[NUI_ST_LIGHT_ACTIVE]);
        if (spec->states[NUI_ST_FOCUS]) nui_style_base_merge(&foc, spec->states[NUI_ST_FOCUS]);
        if (dark_now && spec->states[NUI_ST_DARK_FOCUS]) nui_style_base_merge(&foc, spec->states[NUI_ST_DARK_FOCUS]);
        if (!dark_now && spec->states[NUI_ST_LIGHT_FOCUS]) nui_style_base_merge(&foc, spec->states[NUI_ST_LIGHT_FOCUS]);
        if (hov.mask != 0) { GraceStrBuilder *h_sb = grace_sb_with_capacity(96); nui_ssr_push_state_decls(h_sb, &hov, dark_now); hs = grace_html_into_str(h_sb); }
        if (act.mask != 0) { GraceStrBuilder *a_sb = grace_sb_with_capacity(96); nui_ssr_push_state_decls(a_sb, &act, dark_now); as = grace_html_into_str(a_sb); }
        if (foc.mask != 0) { GraceStrBuilder *f_sb = grace_sb_with_capacity(96); nui_ssr_push_state_decls(f_sb, &foc, dark_now); fs = grace_html_into_str(f_sb); }
    }
    *out_hover  = hs ? hs : nui_strdup("");
    *out_active = as ? as : nui_strdup("");
    *out_focus  = fs ? fs : nui_strdup("");
}

static void nui_ssr_write_elem(GraceStrBuilder *sb, NuiSsrCssTable *css, NuiElem *el, NuiElem *parent, int dark_now, int *grad_seq) {
    if (!el || el->style.display == NUI_DISPLAY_NONE) return;

    if (el->kind == NUI_KIND_CANVAS) {
        nui_ssr_write_canvas_svg(sb, css, el, grad_seq, dark_now);
        return;
    }
    if (el->kind == NUI_KIND_WEBVIEW) {
        nui_ssr_write_webview(sb, css, el, parent, dark_now);
        return;
    }

    const char *htag = nui_ssr_html_tag(el);

    /* Deduplicate base + hover/active/focus declarations into a single stylesheet class `.g<id>` */
    GraceStrBuilder *base_sb = grace_sb_with_capacity(160);
    if (el->kind == NUI_KIND_DIVIDER) {
        grace_sb_push_mem(base_sb, "border:0;margin:0;width:100%;", 29);
    } else if (el->kind == NUI_KIND_IMAGE) {
        grace_sb_push_mem(base_sb, "object-fit:cover;", 17);
    } else if (el->kind == NUI_KIND_SWITCH) {
        grace_sb_push_str(base_sb, el->checked ? "background:#6366f1;" : (dark_now ? "background:#3f3f46;" : "background:#d4d4d8;"));
    } else if (el->kind == NUI_KIND_CHECKBOX) {
        if (el->checked) grace_sb_push_mem(base_sb, "background:#6366f1;border:1.5px solid #6366f1;justify-content:center;align-items:center;", 88);
        else grace_sb_push_str(base_sb, dark_now ? "background:transparent;border:1.5px solid #52525b;justify-content:center;align-items:center;" : "background:transparent;border:1.5px solid #a1a1aa;justify-content:center;align-items:center;");
    } else if (el->kind == NUI_KIND_PROGRESS && !el->style.bg.set) {
        grace_sb_push_str(base_sb, dark_now ? "background:#27272a;" : "background:#e4e4e7;");
    }
    nui_ssr_write_inline_style(base_sb, el, parent, dark_now);
    char *base_str = grace_html_into_str(base_sb);
    int cls_id = nui_ssr_register_class(css, base_str, el->has_style_spec ? &el->style_spec : NULL, dark_now);
    free(base_str);

    grace_sb_push_byte(sb, '<');
    grace_sb_push_str(sb, htag);

    if (el->id && el->id[0]) {
        grace_sb_push_mem(sb, " id=\"", 5);
        grace_sb_push_escaped_html(sb, el->id, strlen(el->id));
        grace_sb_push_byte(sb, '"');
    }
    if (cls_id >= 0) {
        char cb[24];
        snprintf(cb, sizeof(cb), " class=\"g%d\"", cls_id);
        grace_sb_push_str(sb, cb);
    }
    if (el->aria_label && el->aria_label[0]) {
        grace_sb_push_mem(sb, " aria-label=\"", 13);
        grace_sb_push_escaped_html(sb, el->aria_label, strlen(el->aria_label));
        grace_sb_push_byte(sb, '"');
    }

    if (el->kind == NUI_KIND_BUTTON) {
        grace_sb_push_mem(sb, " type=\"button\"", 14);
        if (el->disabled) grace_sb_push_mem(sb, " disabled", 9);
    } else if (el->kind == NUI_KIND_LINK) {
        const char *href = (el->href && el->href[0]) ? el->href : "#";
        grace_sb_push_mem(sb, " href=\"", 7);
        grace_sb_push_escaped_html(sb, href, strlen(href));
        grace_sb_push_byte(sb, '"');
        if (el->target && el->target[0]) {
            grace_sb_push_mem(sb, " target=\"", 9);
            grace_sb_push_escaped_html(sb, el->target, strlen(el->target));
            grace_sb_push_byte(sb, '"');
            if (strcmp(el->target, "_blank") == 0) grace_sb_push_mem(sb, " rel=\"noopener noreferrer\"", 26);
        }
    } else if (el->kind == NUI_KIND_INPUT) {
        grace_sb_push_mem(sb, el->is_password ? " type=\"password\"" : " type=\"text\"", el->is_password ? 16 : 12);
        if (el->value && el->value[0]) {
            grace_sb_push_mem(sb, " value=\"", 8);
            grace_sb_push_escaped_html(sb, el->value, strlen(el->value));
            grace_sb_push_byte(sb, '"');
        }
        if (el->placeholder && el->placeholder[0]) {
            grace_sb_push_mem(sb, " placeholder=\"", 14);
            grace_sb_push_escaped_html(sb, el->placeholder, strlen(el->placeholder));
            grace_sb_push_byte(sb, '"');
        }
        if (el->disabled) grace_sb_push_mem(sb, " disabled", 9);
    } else if (el->kind == NUI_KIND_TEXTAREA) {
        if (el->placeholder && el->placeholder[0]) {
            grace_sb_push_mem(sb, " placeholder=\"", 14);
            grace_sb_push_escaped_html(sb, el->placeholder, strlen(el->placeholder));
            grace_sb_push_byte(sb, '"');
        }
        if (el->disabled) grace_sb_push_mem(sb, " disabled", 9);
    } else if (el->kind == NUI_KIND_IMAGE) {
        if (el->src && el->src[0]) {
            grace_sb_push_mem(sb, " src=\"", 6);
            grace_sb_push_escaped_html(sb, el->src, strlen(el->src));
            grace_sb_push_byte(sb, '"');
        }
    } else if (el->kind == NUI_KIND_SWITCH) {
        grace_sb_push_mem(sb, el->checked ? " role=\"switch\" aria-checked=\"true\"" : " role=\"switch\" aria-checked=\"false\"", el->checked ? 34 : 35);
    } else if (el->kind == NUI_KIND_CHECKBOX) {
        grace_sb_push_mem(sb, el->checked ? " role=\"checkbox\" aria-checked=\"true\"" : " role=\"checkbox\" aria-checked=\"false\"", el->checked ? 36 : 37);
    } else if (el->kind == NUI_KIND_SLIDER) {
        grace_sb_push_mem(sb, " role=\"slider\"", 14);
    } else if (el->kind == NUI_KIND_PROGRESS) {
        grace_sb_push_mem(sb, " role=\"progressbar\"", 19);
    }
    grace_sb_push_byte(sb, '>');

    /* Void tags */
    if (el->kind == NUI_KIND_INPUT || el->kind == NUI_KIND_IMAGE || el->kind == NUI_KIND_DIVIDER) {
        return;
    }

    /* Special built-in interactive visual widgets (all styles emitted to stylesheet classes) */
    if (el->kind == NUI_KIND_SWITCH) {
        double h = el->h > 1.0 ? el->h : 24.0;
        double w = el->w > 1.0 ? el->w : 44.0;
        double ksz = nui_fmaxd(12.0, h - 4.0);
        double kx = el->checked ? (w - ksz - 2.0) : 2.0;
        GraceStrBuilder *ks = grace_sb_with_capacity(96);
        grace_sb_push_mem(ks, "position:absolute;border-radius:9999px;background:#fff;width:", 61);
        nui_ssr_push_num(ks, ksz, 2); grace_sb_push_mem(ks, "px;height:", 10);
        nui_ssr_push_num(ks, ksz, 2); grace_sb_push_mem(ks, "px;top:", 7);
        nui_ssr_push_num(ks, (h - ksz) * 0.5, 2); grace_sb_push_mem(ks, "px;left:", 8);
        nui_ssr_push_num(ks, kx, 2); grace_sb_push_mem(ks, "px;", 3);
        char *kstr = grace_html_into_str(ks);
        int kcls = nui_ssr_register_class(css, kstr, NULL, dark_now);
        free(kstr);
        char kb[40];
        snprintf(kb, sizeof(kb), "<div class=\"g%d\"></div>", kcls);
        grace_sb_push_str(sb, kb);
    } else if (el->kind == NUI_KIND_CHECKBOX) {
        if (el->checked) {
            grace_sb_push_mem(sb, "<svg width=\"12\" height=\"12\" viewBox=\"0 0 12 12\" fill=\"none\"><path d=\"M2.2 6.3L4.8 8.8L9.8 3.2\" stroke=\"#fff\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/></svg>", 180);
        }
    } else if (el->kind == NUI_KIND_SLIDER) {
        double span = el->slider_max - el->slider_min;
        double t = span > 1e-9 ? nui_clampd((el->slider_val - el->slider_min) / span, 0.0, 1.0) : 0.0;
        GraceStrBuilder *trs = grace_sb_with_capacity(112);
        grace_sb_push_mem(trs, "position:absolute;left:8px;right:8px;top:50%;height:4px;margin-top:-2px;border-radius:9999px;background:", 104);
        grace_sb_push_str(trs, dark_now ? "#27272a;" : "#e4e4e7;");
        char *trstr = grace_html_into_str(trs);
        int trcls = nui_ssr_register_class(css, trstr, NULL, dark_now);
        free(trstr);

        GraceStrBuilder *fis = grace_sb_with_capacity(96);
        grace_sb_push_mem(fis, "height:4px;border-radius:9999px;width:", 38);
        nui_ssr_push_num(fis, t * 100.0, 2);
        grace_sb_push_mem(fis, "%;background:", 13);
        if (el->style.color.set) nui_ssr_push_color(fis, el->style.color); else grace_sb_push_mem(fis, "#6366f1", 7);
        grace_sb_push_byte(fis, ';');
        char *fistr = grace_html_into_str(fis);
        int ficls = nui_ssr_register_class(css, fistr, NULL, dark_now);
        free(fistr);

        GraceStrBuilder *ths = grace_sb_with_capacity(144);
        grace_sb_push_mem(ths, "position:absolute;top:50%;margin-top:-8px;width:16px;height:16px;border-radius:9999px;background:#fff;border:1.5px solid ", 122);
        if (el->style.color.set) nui_ssr_push_color(ths, el->style.color); else grace_sb_push_mem(ths, "#6366f1", 7);
        grace_sb_push_mem(ths, ";left:calc(8px + (100% - 16px) * ", 33);
        nui_ssr_push_num(ths, t, 4);
        grace_sb_push_mem(ths, " - 8px);", 8);
        char *thstr = grace_html_into_str(ths);
        int thcls = nui_ssr_register_class(css, thstr, NULL, dark_now);
        free(thstr);

        char slb[96];
        snprintf(slb, sizeof(slb), "<div class=\"g%d\"><div class=\"g%d\"></div></div><div class=\"g%d\"></div>", trcls, ficls, thcls);
        grace_sb_push_str(sb, slb);
    } else if (el->kind == NUI_KIND_PROGRESS) {
        double pct = nui_clampd(el->progress_val, 0.0, 1.0) * 100.0;
        GraceStrBuilder *ps = grace_sb_with_capacity(64);
        grace_sb_push_mem(ps, "height:100%;width:", 18);
        nui_ssr_push_num(ps, pct, 2);
        grace_sb_push_mem(ps, "%;background:", 13);
        if (el->style.color.set) nui_ssr_push_color(ps, el->style.color); else grace_sb_push_mem(ps, "#6366f1", 7);
        grace_sb_push_byte(ps, ';');
        char *pstr = grace_html_into_str(ps);
        int pcls = nui_ssr_register_class(css, pstr, NULL, dark_now);
        free(pstr);
        char pb[40];
        snprintf(pb, sizeof(pb), "<div class=\"g%d\"></div>", pcls);
        grace_sb_push_str(sb, pb);
    } else if (el->kind == NUI_KIND_TEXTAREA) {
        if (el->value && el->value[0]) grace_sb_push_escaped_html(sb, el->value, strlen(el->value));
    } else if (el->child_len == 0 && el->text && el->text[0]) {
        grace_sb_push_escaped_html(sb, el->text, strlen(el->text));
    } else {
        for (int i = 0; i < el->child_len; i++) {
            nui_ssr_write_elem(sb, css, el->children[i], el, dark_now, grad_seq);
        }
    }

    grace_sb_push_mem(sb, "</", 2);
    grace_sb_push_str(sb, htag);
    grace_sb_push_byte(sb, '>');
}

static void nui_win_render_ssr_parts(NuiWindow *win, GraceStrBuilder *out_css, GraceStrBuilder *out_body) {
    if (!win) return;
    int prev_headless = win->headless;
    g_nui_ssr_active++;
    if (win->router && win->router->root_route && win->app) {
        NuiRouter *r = win->router;
        for (int i = 0; i < r->cur_match.depth; i++) {
            NuiRoute *rt = r->cur_match.chain[i];
            if (!rt || !rt->loader_cb) continue;
            char *ck = nui_route_make_cache_key(rt, r->path, r->query);
            size_t sk_len = strlen(ck) + 5;
            char *sk = (char *)malloc(sk_len);
            snprintf(sk, sk_len, "__r:%s", ck);
            if (!grace_nui_app_has_ssr_data(win->app, sk)) {
                NuiLoaderEntry *le = nui_router_find_loader(r, rt, ck, 0);
                if (le && le->state == 2 && le->data) {
                    grace_nui_app_set_ssr_data(win->app, sk, le->data);
                }
            }
            free(sk);
            free(ck);
        }
    }
    win->headless = 1;
    win->dirty = 1;
    nui_win_prepare_frame(win);
    int dark_now = nui_win_effective_dark(win) ? 1 : 0;

    NuiSsrCssTable css_tbl;
    nui_ssr_css_init(&css_tbl);
    int grad_seq = 0;
    if (win->root) {
        nui_ssr_write_elem(out_body, &css_tbl, win->root, NULL, dark_now, &grad_seq);
    }
    if (css_tbl.css && css_tbl.css->len > 0) {
        grace_sb_push_mem(out_css, (const char *)css_tbl.css->data, (size_t)css_tbl.css->len);
    }
    nui_ssr_css_free(&css_tbl);

    win->headless = prev_headless;
    g_nui_ssr_active--;
}

char *grace_nui_win_render_ssr(void *win_p) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return nui_strdup("");
    GraceStrBuilder *css_sb = grace_sb_with_capacity(512);
    GraceStrBuilder *body_sb = grace_sb_with_capacity(8192);
    nui_win_render_ssr_parts(win, css_sb, body_sb);
    GraceStrBuilder *out = grace_sb_with_capacity(css_sb->len + body_sb->len + 64);
    if (css_sb->len > 0) {
        grace_sb_push_mem(out, "<style>", 7);
        grace_sb_push_mem(out, (const char *)css_sb->data, (size_t)css_sb->len);
        grace_sb_push_mem(out, "</style>", 8);
    }
    if (body_sb->len > 0) {
        grace_sb_push_mem(out, (const char *)body_sb->data, (size_t)body_sb->len);
    }
    grace_sb_free(css_sb);
    grace_sb_free(body_sb);
    return grace_html_into_str(out);
}

char *grace_nui_win_render_ssr_document(void *win_p, const char *js_url, const char *wasm_url) {
    NuiWindow *win = (NuiWindow *)win_p;
    if (!win) return nui_strdup("");
    GraceStrBuilder *css_sb = grace_sb_with_capacity(1024);
    GraceStrBuilder *body_sb = grace_sb_with_capacity(16384);
    nui_win_render_ssr_parts(win, css_sb, body_sb);

    int dark_now = nui_win_effective_dark(win) ? 1 : 0;
    NuiColor page_bg = (win->root && win->root->style.bg.set && win->root->style.bg.a > 0.5f)
        ? win->root->style.bg
        : nui_hex_u32(dark_now ? 0x050505 : 0xfafafa, 1.0f);

    GraceStrBuilder *doc = grace_sb_with_capacity(body_sb->len + css_sb->len + 2048);
    grace_sb_push_str(doc, "<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n");
    grace_sb_push_str(doc, "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n");
    grace_sb_push_str(doc, "<meta name=\"theme-color\" content=\"");
    nui_ssr_push_color(doc, page_bg);
    grace_sb_push_str(doc, "\">\n");
    grace_sb_push_str(doc, "<link rel=\"icon\" type=\"image/svg+xml\" href=\"/favicon.svg\">\n");
    grace_sb_push_str(doc, "<link rel=\"preconnect\" href=\"https://fonts.googleapis.com\">\n");
    grace_sb_push_str(doc, "<link rel=\"preconnect\" href=\"https://fonts.gstatic.com\" crossorigin>\n");
    grace_sb_push_str(doc, "<link rel=\"stylesheet\" href=\"https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700;800;900&family=JetBrains+Mono:wght@400;500;600;700&display=swap\">\n");
    grace_sb_push_str(doc, "<title>");
    const char *title = (win->title && win->title[0]) ? win->title : "Grace";
    grace_sb_push_escaped_html(doc, title, strlen(title));
    grace_sb_push_str(doc, "</title>\n");
    if (win->description && win->description[0]) {
        grace_sb_push_str(doc, "<meta name=\"description\" content=\"");
        grace_sb_push_escaped_html(doc, win->description, strlen(win->description));
        grace_sb_push_str(doc, "\">\n");
    }
    grace_sb_push_str(doc, "<style>\n");
    grace_sb_push_str(doc, dark_now
        ? ":root{color-scheme:dark;--g-sans:'Inter','Helvetica Neue','Neue Haas Grotesk',-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;--g-mono:'JetBrains Mono',ui-monospace,'SFMono-Regular',Menlo,Consolas,monospace}\n"
        : ":root{color-scheme:light;--g-sans:'Inter','Helvetica Neue','Neue Haas Grotesk',-apple-system,BlinkMacSystemFont,'Segoe UI',Roboto,sans-serif;--g-mono:'JetBrains Mono',ui-monospace,'SFMono-Regular',Menlo,Consolas,monospace}\n");
    grace_sb_push_str(doc, "*,*::before,*::after{box-sizing:border-box}\n");
    grace_sb_push_str(doc, "html,body{margin:0;padding:0;min-height:100%;width:100%;overflow-x:clip;background:");
    nui_ssr_push_color(doc, page_bg);
    grace_sb_push_str(doc, ";font-family:var(--g-sans);-webkit-font-smoothing:antialiased;-moz-osx-font-smoothing:grayscale}\n");
    grace_sb_push_str(doc, "#grace-root{position:relative;width:100%;min-height:100vh;display:flex;flex-direction:column}\n");
    grace_sb_push_str(doc, "button{appearance:none;background:transparent;border:0;padding:0;margin:0;color:inherit;font:inherit;text-align:inherit}\n");
    grace_sb_push_str(doc, "input,textarea{appearance:none;outline:none;resize:none;margin:0;font:inherit;color:inherit}\n");
    grace_sb_push_str(doc, "a{color:inherit;text-decoration:none}\n");
    grace_sb_push_str(doc, "h1,h2,h3,p,code{margin:0;font-size:inherit;font-weight:inherit;font-family:inherit}\n");
    grace_sb_push_str(doc, "::selection{background:#ff3b1f;color:#050505}\n");
    grace_sb_push_str(doc, "@media(max-width:859px){#docs-sidebar,#std-sidebar{display:none!important}}\n");
    if (css_sb->len > 0) {
        grace_sb_push_mem(doc, (const char *)css_sb->data, (size_t)css_sb->len);
        grace_sb_push_byte(doc, '\n');
    }
    grace_sb_push_str(doc, "</style>\n</head>\n<body>\n<div id=\"grace-root\" data-grace-ssr=\"1\">");
    if (body_sb->len > 0) {
        grace_sb_push_mem(doc, (const char *)body_sb->data, (size_t)body_sb->len);
    }
    grace_sb_push_str(doc, "</div>\n");
    if (win->app && win->app->ssr_len > 0) {
        grace_sb_push_str(doc, "<script id=\"__grace-state\" type=\"application/json\">{");
        for (int i = 0; i < win->app->ssr_len; i++) {
            if (i > 0) grace_sb_push_byte(doc, ',');
            GraceStrBuilder *ksb = grace_sb_with_capacity(64);
            grace_ui_push_json_str(ksb, win->app->ssr_keys[i]);
            char *kjson = grace_sb_finish(ksb);
            grace_sb_free(ksb);
            for (const char *p = kjson; *p; p++) {
                if (p[0] == '<' && p[1] == '/') { grace_sb_push_mem(doc, "<\\/", 3); p++; }
                else grace_sb_push_byte(doc, *p);
            }
            free(kjson);
            grace_sb_push_byte(doc, ':');
            GraceStrBuilder *vsb = grace_sb_with_capacity(128);
            grace_ui_push_json_str(vsb, win->app->ssr_vals[i]);
            char *vjson = grace_sb_finish(vsb);
            grace_sb_free(vsb);
            for (const char *p = vjson; *p; p++) {
                if (p[0] == '<' && p[1] == '/') { grace_sb_push_mem(doc, "<\\/", 3); p++; }
                else grace_sb_push_byte(doc, *p);
            }
            free(vjson);
        }
        grace_sb_push_str(doc, "}</script>\n");
    }
    if (js_url && js_url[0] && wasm_url && wasm_url[0]) {
        grace_sb_push_str(doc, "<script src=\"");
        grace_sb_push_escaped_html(doc, js_url, strlen(js_url));
        grace_sb_push_str(doc, "\"></script>\n<script>window.__graceBootWeb({wasmUrl:\"");
        grace_sb_push_escaped_html(doc, wasm_url, strlen(wasm_url));
        grace_sb_push_str(doc, "\"});</script>\n");
    }
    grace_sb_push_str(doc, "</body>\n</html>\n");

    grace_sb_free(css_sb);
    grace_sb_free(body_sb);
    return grace_html_into_str(doc);
}

int64_t grace_nui_app_prerender(void *app_p, const char *out_dir, const char *js_url, const char *wasm_url) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app || !out_dir || !out_dir[0] || app->win_len <= 0 || !app->windows[0]) return -1;
    NuiWindow *win = app->windows[0];
    NuiRouter *router = win->router ? win->router : (app->router ? app->router : g_nui_active_router);

    if (!grace_fs_mkdir_all(out_dir)) return -1;

    if (router && router->root_route && !router->ssg_collected) {
        nui_router_collect_ssg_routes(router);
    }

    int count = 0;
    int n_routes = (router && router->route_len > 0) ? router->route_len : 1;
    g_nui_ssr_active++;
    for (int i = 0; i < n_routes; i++) {
        const char *route = (router && router->route_len > 0) ? router->routes[i] : "/";
        grace_nui_app_clear_ssr_data(app);
        if (router) {
            nui_router_clear_loader_cache(router);
            nui_router_apply(router, route, 0);
        }
        if (app->on_ssr_cb) {
            nui_call_closure1(app->on_ssr_cb, (int64_t)(uintptr_t)route);
        }

        char *html = grace_nui_win_render_ssr_document(win, js_url, wasm_url);

        /* Map route -> static file path: "/" -> "<out>/index.html", "/docs/tour" -> "<out>/docs/tour/index.html" */
        char file_path[2048];
        if (strcmp(route, "/") == 0) {
            snprintf(file_path, sizeof(file_path), "%s/index.html", out_dir);
        } else {
            size_t rlen = strlen(route);
            if (rlen >= 5 && strcmp(route + rlen - 5, ".html") == 0) {
                snprintf(file_path, sizeof(file_path), "%s%s", out_dir, route);
            } else {
                char dir_path[2048];
                snprintf(dir_path, sizeof(dir_path), "%s%s", out_dir, route);
                (void)grace_fs_mkdir_all(dir_path);
                snprintf(file_path, sizeof(file_path), "%s/index.html", dir_path);
            }
        }

        /* Ensure parent directory exists for nested `.html` paths too */
        char *last_sl = strrchr(file_path, '/');
        if (last_sl) {
            char pdir[2048];
            size_t plen = (size_t)(last_sl - file_path);
            if (plen > 0 && plen < sizeof(pdir)) {
                memcpy(pdir, file_path, plen);
                pdir[plen] = '\0';
                (void)grace_fs_mkdir_all(pdir);
            }
        }

        int64_t ok = grace_fs_write_text(file_path, html);
        free(html);
        if (!ok) {
            g_nui_ssr_active--;
            return -1;
        }
        count++;
    }
    g_nui_ssr_active--;
    return (int64_t)count;
}

/* ==========================================================================
 * Full-Stack Server Functions (`@server fn` RPC), Async `fetch`, SSR State & Live Server
 * ========================================================================== */

typedef char *(*GraceRpcHandlerFn)(const char *req_json);

typedef struct GraceRpcEntry {
    char *name;
    GraceRpcHandlerFn fn;
} GraceRpcEntry;

static GraceRpcEntry *g_grace_rpc_entries = NULL;
static int g_grace_rpc_len = 0;
static int g_grace_rpc_cap = 0;

void grace_rpc_register(const char *name, void *fn_ptr) {
    if (!name || !name[0] || !fn_ptr) return;
    for (int i = 0; i < g_grace_rpc_len; i++) {
        if (strcmp(g_grace_rpc_entries[i].name, name) == 0) {
            g_grace_rpc_entries[i].fn = (GraceRpcHandlerFn)fn_ptr;
            return;
        }
    }
    if (g_grace_rpc_len >= g_grace_rpc_cap) {
        g_grace_rpc_cap = g_grace_rpc_cap ? g_grace_rpc_cap * 2 : 16;
        g_grace_rpc_entries = (GraceRpcEntry *)realloc(
            g_grace_rpc_entries, (size_t)g_grace_rpc_cap * sizeof(GraceRpcEntry)
        );
    }
    g_grace_rpc_entries[g_grace_rpc_len].name = nui_strdup(name);
    g_grace_rpc_entries[g_grace_rpc_len].fn = (GraceRpcHandlerFn)fn_ptr;
    g_grace_rpc_len++;
}

int64_t grace_rpc_count(void) {
    return (int64_t)g_grace_rpc_len;
}

void grace_rpc_warn_client_direct(const char *name) {
    fprintf(stderr, "[grace] error: @server fn `%s` cannot run directly in the browser; call `%s.rpc(...)` instead\n",
            name ? name : "", name ? name : "");
}

char *grace_rpc_dispatch(const char *name, const char *req_json, int *out_status) {
    if (out_status) *out_status = 404;
    if (!name || !name[0]) {
        return nui_strdup("{\"ok\":false,\"error\":\"missing rpc function name\"}");
    }
    for (int i = 0; i < g_grace_rpc_len; i++) {
        if (strcmp(g_grace_rpc_entries[i].name, name) == 0 && g_grace_rpc_entries[i].fn) {
            char *res = g_grace_rpc_entries[i].fn(req_json ? req_json : "[]");
            if (!res) {
                if (out_status) *out_status = 500;
                return nui_strdup("{\"ok\":false,\"error\":\"rpc handler returned null\"}");
            }
            if (out_status) *out_status = 200;
            return res;
        }
    }
    return nui_strdup("{\"ok\":false,\"error\":\"unknown rpc function\"}");
}

/* ---------- SSR Hydration State (`<script id="__grace-state">`) ---------- */

void grace_nui_app_set_ssr_data(void *app_p, const char *key, const char *val) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app || !key || !key[0]) return;
    const char *v = val ? val : "";
    for (int i = 0; i < app->ssr_len; i++) {
        if (strcmp(app->ssr_keys[i], key) == 0) {
            nui_set_str(&app->ssr_vals[i], v);
            return;
        }
    }
    if (app->ssr_len >= app->ssr_cap) {
        app->ssr_cap = app->ssr_cap ? app->ssr_cap * 2 : 8;
        app->ssr_keys = (char **)realloc(app->ssr_keys, (size_t)app->ssr_cap * sizeof(char *));
        app->ssr_vals = (char **)realloc(app->ssr_vals, (size_t)app->ssr_cap * sizeof(char *));
    }
    app->ssr_keys[app->ssr_len] = nui_strdup(key);
    app->ssr_vals[app->ssr_len] = nui_strdup(v);
    app->ssr_len++;
}

char *grace_nui_app_get_ssr_data(void *app_p, const char *key) {
    NuiApp *app = (NuiApp *)app_p;
    if (!key || !key[0]) return nui_strdup("");
    if (app) {
        for (int i = 0; i < app->ssr_len; i++) {
            if (strcmp(app->ssr_keys[i], key) == 0) {
                return nui_strdup(app->ssr_vals[i]);
            }
        }
    }
#ifdef __wasm__
    return nui_web_get_ssr_data(key);
#else
    return nui_strdup("");
#endif
}

int64_t grace_nui_app_has_ssr_data(void *app_p, const char *key) {
    NuiApp *app = (NuiApp *)app_p;
    if (!key || !key[0]) return 0;
    if (app) {
        for (int i = 0; i < app->ssr_len; i++) {
            if (strcmp(app->ssr_keys[i], key) == 0) return 1;
        }
    }
#ifdef __wasm__
    return nui_web_has_ssr_data(key) ? 1 : 0;
#else
    return 0;
#endif
}

void grace_nui_app_clear_ssr_data(void *app_p) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return;
    for (int i = 0; i < app->ssr_len; i++) {
        free(app->ssr_keys[i]);
        free(app->ssr_vals[i]);
    }
    app->ssr_len = 0;
}

void grace_nui_app_on_ssr(void *app_p, int64_t cb_i64) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return;
    app->on_ssr_cb = (GraceClosure *)(uintptr_t)cb_i64;
}

void grace_nui_app_set_api_base(void *app_p, const char *base_url) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return;
    nui_set_str(&app->api_base, base_url ? base_url : "");
}

/* ---------- Cross-Platform Async `fetch` & Typed RPC Client Bridge ---------- */

#if !defined(_WIN32) && !defined(__wasm__)
static pthread_mutex_t g_nui_fetch_mu = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_nui_ssr_server_mu = PTHREAD_MUTEX_INITIALIZER;
#endif

static void nui_app_flush_dirty_windows(NuiApp *app) {
    if (!app) return;
    for (int i = 0; i < app->win_len; i++) {
        NuiWindow *w = app->windows[i];
        if (!w || w->closed) continue;
        if (w->dirty && w->render_cb) {
            if (w->headless || app->headless_only) nui_win_prepare_frame(w);
            else if (w->plat_win) nui_plat_win_request_redraw(w);
        }
    }
}

static void nui_app_deliver_fetch(NuiApp *app, int64_t req_id, int64_t status, const char *body) {
    if (!app) return;
    GraceClosure *cb = NULL;
    for (int i = 0; i < app->fetch_len; i++) {
        NuiFetchReq *f = app->fetches[i];
        if (f && f->id == req_id && !f->dispatched) {
            f->dispatched = 1;
            cb = f->cb;
            free(f->body);
            free(f->method);
            free(f->url);
            free(f->req_body);
            free(f->ctype);
            free(f);
            app->fetches[i] = app->fetches[app->fetch_len - 1];
            app->fetch_len--;
            break;
        }
    }
    if (cb) {
        nui_call_closure2(cb, status, (int64_t)(uintptr_t)(body ? body : ""));
        nui_app_flush_dirty_windows(app);
    }
}

#if !defined(_WIN32) && !defined(__wasm__)
static void *nui_fetch_bg_worker(void *arg) {
    NuiFetchReq *req = (NuiFetchReq *)arg;
    GraceHttpClientResp *resp = grace_http_client_request(
        req->method ? req->method : "GET",
        req->url ? req->url : "",
        req->req_body ? req->req_body : "",
        req->ctype ? req->ctype : "",
        "X-Grace-Rpc: 1\r\n"
    );
    int64_t st = grace_http_cresp_status(resp);
    char *b = grace_http_cresp_body(resp);
    grace_http_cresp_free(resp);

    pthread_mutex_lock(&g_nui_fetch_mu);
    req->status = st;
    req->body = b;
    req->done = 1;
    pthread_mutex_unlock(&g_nui_fetch_mu);
    return NULL;
}

static int64_t nui_fetch_drain_trampoline(void *env) {
    NuiApp *app = (NuiApp *)env;
    if (!app) return 0;
    int pending = 0;
    for (;;) {
        NuiFetchReq *ready = NULL;
        pthread_mutex_lock(&g_nui_fetch_mu);
        pending = 0;
        for (int i = 0; i < app->fetch_len; i++) {
            NuiFetchReq *f = app->fetches[i];
            if (!f) continue;
            if (f->done) {
                ready = f;
                app->fetches[i] = app->fetches[app->fetch_len - 1];
                app->fetch_len--;
                break;
            }
            pending++;
        }
        if (!ready) {
            for (int i = 0; i < app->fetch_len; i++) {
                if (app->fetches[i]) pending++;
            }
        }
        pthread_mutex_unlock(&g_nui_fetch_mu);

        if (!ready) break;
        GraceClosure *cb = ready->cb;
        int64_t st = ready->status;
        char *body = ready->body;
        free(ready->method);
        free(ready->url);
        free(ready->req_body);
        free(ready->ctype);
        free(ready);
        if (cb) {
            nui_call_closure2(cb, st, (int64_t)(uintptr_t)(body ? body : ""));
            nui_app_flush_dirty_windows(app);
        }
        free(body);
    }
    if (pending == 0 && app->fetch_drain_timer_id > 0) {
        grace_nui_app_cancel_timer(app, app->fetch_drain_timer_id);
        app->fetch_drain_timer_id = 0;
    }
    return 0;
}
#endif

static char *nui_resolve_fetch_url(NuiApp *app, const char *url) {
    if (!url || !url[0]) return nui_strdup("/");
    if (nui_starts_with(url, "http://") || nui_starts_with(url, "https://")) {
        return nui_strdup(url);
    }
    if (app && app->api_base && app->api_base[0]) {
        size_t bl = strlen(app->api_base);
        while (bl > 0 && app->api_base[bl - 1] == '/') bl--;
        size_t ul = strlen(url);
        int need_sl = (url[0] != '/');
        char *out = (char *)malloc(bl + ul + (need_sl ? 2 : 1));
        memcpy(out, app->api_base, bl);
        size_t pos = bl;
        if (need_sl) out[pos++] = '/';
        memcpy(out + pos, url, ul);
        out[pos + ul] = '\0';
        return out;
    }
    return nui_strdup(url);
}

void grace_nui_app_fetch(void *app_p, const char *method, const char *url, const char *body, const char *ctype, int64_t cb_i64) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) app = g_nui_active_app;
    GraceClosure *cb = (GraceClosure *)(uintptr_t)cb_i64;
    const char *m = (method && method[0]) ? method : "GET";
    const char *u = (url && url[0]) ? url : "/";
    const char *b = body ? body : "";
    const char *ct = ctype ? ctype : "";

#ifdef __wasm__
    if (!app) return;
    char *full_url = nui_resolve_fetch_url(app, u);
    NuiFetchReq *req = (NuiFetchReq *)calloc(1, sizeof(NuiFetchReq));
    req->id = ++app->next_fetch_id;
    req->cb = cb;
    req->app = app;
    if (app->fetch_len >= app->fetch_cap) {
        app->fetch_cap = app->fetch_cap ? app->fetch_cap * 2 : 8;
        app->fetches = (NuiFetchReq **)realloc(app->fetches, (size_t)app->fetch_cap * sizeof(NuiFetchReq *));
    }
    app->fetches[app->fetch_len++] = req;
    nui_web_fetch((int32_t)req->id, m, full_url, b, ct);
    free(full_url);
#else
    /* Local in-process RPC dispatch when targeting `/_rpc/...` with no remote api_base */
    if ((!app || !app->api_base || !app->api_base[0]) && nui_starts_with(u, "/_rpc/")) {
        int st = 404;
        char *res = grace_rpc_dispatch(u + 6, b, &st);
        if (cb) {
            nui_call_closure2(cb, (int64_t)st, (int64_t)(uintptr_t)(res ? res : ""));
            if (app) nui_app_flush_dirty_windows(app);
        }
        free(res);
        return;
    }
    char *full_url = nui_resolve_fetch_url(app, u);
#if !defined(_WIN32)
    if (app && app->running && !app->headless_only && app->plat_inited) {
        NuiFetchReq *req = (NuiFetchReq *)calloc(1, sizeof(NuiFetchReq));
        req->id = ++app->next_fetch_id;
        req->cb = cb;
        req->app = app;
        req->method = nui_strdup(m);
        req->url = full_url;
        req->req_body = nui_strdup(b);
        req->ctype = nui_strdup(ct);

        pthread_mutex_lock(&g_nui_fetch_mu);
        if (app->fetch_len >= app->fetch_cap) {
            app->fetch_cap = app->fetch_cap ? app->fetch_cap * 2 : 8;
            app->fetches = (NuiFetchReq **)realloc(app->fetches, (size_t)app->fetch_cap * sizeof(NuiFetchReq *));
        }
        app->fetches[app->fetch_len++] = req;
        pthread_mutex_unlock(&g_nui_fetch_mu);

        if (app->fetch_drain_timer_id == 0) {
            app->fetch_drain_cl.fn = (void *)nui_fetch_drain_trampoline;
            app->fetch_drain_cl.env = app;
            app->fetch_drain_timer_id = nui_app_add_timer(app, 16, (int64_t)(uintptr_t)&app->fetch_drain_cl, 1);
        }
        pthread_t th;
        if (pthread_create(&th, NULL, nui_fetch_bg_worker, req) == 0) {
            pthread_detach(th);
            return;
        }
        /* Thread spawn fallback: run inline below */
    }
#endif
    GraceHttpClientResp *resp = grace_http_client_request(m, full_url, b, ct, "X-Grace-Rpc: 1\r\n");
    int64_t st = grace_http_cresp_status(resp);
    char *rb = grace_http_cresp_body(resp);
    grace_http_cresp_free(resp);
    free(full_url);
    if (cb) {
        nui_call_closure2(cb, st, (int64_t)(uintptr_t)(rb ? rb : ""));
        if (app) nui_app_flush_dirty_windows(app);
    }
    free(rb);
#endif
}

void grace_nui_app_fetch_get(void *app_p, const char *url, int64_t cb_i64) {
    grace_nui_app_fetch(app_p, "GET", url, "", "", cb_i64);
}

void grace_nui_app_fetch_post(void *app_p, const char *url, const char *body, int64_t cb_i64) {
    grace_nui_app_fetch(app_p, "POST", url, body, "application/json", cb_i64);
}

void grace_nui_rpc_call(const char *endpoint, const char *args_json, int64_t cb_i64) {
    grace_nui_app_fetch(g_nui_active_app, "POST", endpoint, args_json ? args_json : "[]", "application/json", cb_i64);
}

/* ---------- Built-In Full-Stack Live SSR + RPC Server (`app.serve`) ---------- */

#ifndef __wasm__
static GraceHttpResp *nui_http_rpc_hook(void *ctx, GraceHttpReq *req) {
    (void)ctx;
    if (!req) return grace_http_resp_new(400, "application/json; charset=utf-8", "{\"ok\":false,\"error\":\"bad request\"}");
    if (strcmp(req->method, "OPTIONS") == 0) {
        return grace_http_resp_new(204, "", "");
    }
    if (strcmp(req->method, "POST") != 0) {
        return grace_http_resp_new(405, "application/json; charset=utf-8", "{\"ok\":false,\"error\":\"method not allowed\"}");
    }
    const char *fn_name = (req->path && strlen(req->path) > 6) ? (req->path + 6) : "";
    int st = 404;
    char *body = grace_rpc_dispatch(fn_name, (req->body && req->body[0]) ? req->body : "[]", &st);
    GraceHttpResp *r = grace_http_resp_new((int64_t)st, "application/json; charset=utf-8", body ? body : "{}");
    free(body);
    grace_http_resp_header(r, "Cache-Control", "no-store");
    return r;
}

static GraceHttpResp *nui_http_ssr_hook(void *ctx, GraceHttpReq *req) {
    NuiApp *app = (NuiApp *)ctx;
    if (!app || app->win_len <= 0 || !app->windows[0]) {
        return grace_http_resp_new(500, "text/plain; charset=utf-8", "No UI window configured\n");
    }
    NuiWindow *win = app->windows[0];
    NuiRouter *router = win->router ? win->router : (app->router ? app->router : g_nui_active_router);

    char full_url[2048];
    if (req && req->raw_query && req->raw_query[0]) {
        snprintf(full_url, sizeof(full_url), "%s?%s", req->path ? req->path : "/", req->raw_query);
    } else {
        snprintf(full_url, sizeof(full_url), "%s", (req && req->path && req->path[0]) ? req->path : "/");
    }

#if !defined(_WIN32)
    pthread_mutex_lock(&g_nui_ssr_server_mu);
#endif
    g_nui_ssr_active++;
    grace_nui_app_clear_ssr_data(app);
    win->http_status = 200;
    char *redir_loc = NULL;
    if (router) {
        nui_router_clear_loader_cache(router);
        nui_router_apply(router, full_url, 0);
        if (router->last_redirect_url && router->last_redirect_url[0]) {
            redir_loc = nui_strdup(router->last_redirect_url);
        }
    }
    if (redir_loc) {
        g_nui_ssr_active--;
#if !defined(_WIN32)
        pthread_mutex_unlock(&g_nui_ssr_server_mu);
#endif
        GraceHttpResp *rr = grace_http_resp_new(302, "text/plain; charset=utf-8", "");
        grace_http_resp_header(rr, "Location", redir_loc);
        grace_http_resp_header(rr, "Cache-Control", "no-store");
        free(redir_loc);
        return rr;
    }
    if (app->on_ssr_cb) {
        nui_call_closure1(app->on_ssr_cb, (int64_t)(uintptr_t)full_url);
    }
    char *html = grace_nui_win_render_ssr_document(win, "/grace_web.js", "/app.wasm");
    int64_t status = win->http_status > 0 ? win->http_status : 200;
    g_nui_ssr_active--;
#if !defined(_WIN32)
    pthread_mutex_unlock(&g_nui_ssr_server_mu);
#endif

    GraceHttpResp *r = grace_http_resp_new(status, "text/html; charset=utf-8", html ? html : "");
    free(html);
    grace_http_resp_header(r, "Cache-Control", "no-store");
    return r;
}

static GraceHttpServer *nui_app_build_http_server(NuiApp *app, const char *static_dir) {
    GraceHttpServer *s = grace_http_new();
    if (static_dir && static_dir[0]) grace_http_static_dir(s, static_dir);
    grace_http_set_ui_hooks(s, nui_http_rpc_hook, nui_http_ssr_hook, app);
    return s;
}
#endif

int64_t grace_nui_app_serve(void *app_p, int64_t port, const char *static_dir) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return 1;
#ifdef __wasm__
    (void)port; (void)static_dir;
    return 1;
#else
    GraceHttpServer *s = nui_app_build_http_server(app, static_dir);
    app->active_server = s;
    int64_t rc = grace_http_listen(s, port);
    app->active_server = NULL;
    return rc;
#endif
}

int64_t grace_nui_app_start_server_bg(void *app_p, int64_t port, const char *static_dir) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return -1;
#ifdef __wasm__
    (void)port; (void)static_dir;
    return -1;
#else
    if (app->active_server) {
        grace_http_stop((GraceHttpServer *)app->active_server);
        app->active_server = NULL;
    }
    GraceHttpServer *s = nui_app_build_http_server(app, static_dir);
    if (grace_http_start_bg(s, port) < 0) return -1;
    app->active_server = s;
    return grace_http_bound_port(s);
#endif
}

void grace_nui_app_stop_server(void *app_p) {
    NuiApp *app = (NuiApp *)app_p;
    if (!app) return;
#ifndef __wasm__
    if (app->active_server) {
        grace_http_stop((GraceHttpServer *)app->active_server);
        app->active_server = NULL;
    }
#endif
}
