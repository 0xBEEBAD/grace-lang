/* ==========================================================================
 * runtime/ui_web.c — Grace Native UI WebAssembly + Browser DOM Backend
 *
 * Compiles with `runtime/ui_core.c` into a compact `wasm32-wasi` reactor
 * module (~120-170 KB stripped) and drives real browser DOM elements,
 * HiDPI Canvas2D, and sandboxed `<iframe>` WebViews with `window.grace.postMessage()`
 * IPC via a single zero-JSON binary flush per frame.
 * ========================================================================== */

#ifdef __wasm__

/* ---------- Imports Provided by the Browser Host (`grace_web`) ---------- */

__attribute__((import_module("grace_web"), import_name("init")))
extern void grace_web_js_init(int32_t *out_w, int32_t *out_h, double *out_dpr, int32_t *out_dark);

__attribute__((import_module("grace_web"), import_name("flush")))
extern void grace_web_js_flush(const void *buf, int32_t len);

__attribute__((import_module("grace_web"), import_name("request_frame")))
extern void grace_web_js_request_frame(void);

__attribute__((import_module("grace_web"), import_name("set_title")))
extern void grace_web_js_set_title(const char *ptr, int32_t len);

__attribute__((import_module("grace_web"), import_name("measure_text")))
extern void grace_web_js_measure_text(
    const char *ptr, int32_t len, double font_size, int32_t weight, int32_t mono,
    double letter_spacing, double line_height,
    double max_w, double *out_w, double *out_h
);

__attribute__((import_module("grace_web"), import_name("is_dark")))
extern int32_t grace_web_js_is_dark(void);

__attribute__((import_module("grace_web"), import_name("timer_set")))
extern void grace_web_js_timer_set(int32_t id, int32_t ms, int32_t repeating);

__attribute__((import_module("grace_web"), import_name("timer_cancel")))
extern void grace_web_js_timer_cancel(int32_t id);

__attribute__((import_module("grace_web"), import_name("webview_cmd")))
extern void grace_web_js_webview_cmd(
    uint32_t uid_lo, uint32_t uid_hi, int32_t cmd,
    const char *a_ptr, int32_t a_len, const char *b_ptr, int32_t b_len
);

__attribute__((import_module("grace_web"), import_name("clipboard_set")))
extern void grace_web_js_clipboard_set(const char *ptr, int32_t len);

__attribute__((import_module("grace_web"), import_name("open_url")))
extern int32_t grace_web_js_open_url(const char *ptr, int32_t len);

__attribute__((import_module("grace_web"), import_name("get_location")))
extern int32_t grace_web_js_get_location(char *buf, int32_t cap);

__attribute__((import_module("grace_web"), import_name("history_push")))
extern void grace_web_js_history_push(const char *ptr, int32_t len);

__attribute__((import_module("grace_web"), import_name("history_replace")))
extern void grace_web_js_history_replace(const char *ptr, int32_t len);

__attribute__((import_module("grace_web"), import_name("history_go")))
extern void grace_web_js_history_go(int32_t delta);

__attribute__((import_module("grace_web"), import_name("set_meta")))
extern void grace_web_js_set_meta(const char *nptr, int32_t nlen, const char *vptr, int32_t vlen);

__attribute__((import_module("grace_web"), import_name("fetch")))
extern void grace_web_js_fetch(
    int32_t req_id,
    const char *mptr, int32_t mlen,
    const char *uptr, int32_t ulen,
    const char *bptr, int32_t blen,
    const char *cptr, int32_t clen
);

__attribute__((import_module("grace_web"), import_name("get_ssr_data")))
extern int32_t grace_web_js_get_ssr_data(const char *kptr, int32_t klen, char *buf, int32_t cap);

__attribute__((import_module("grace_web"), import_name("has_ssr_data")))
extern int32_t grace_web_js_has_ssr_data(const char *kptr, int32_t klen);

static char *nui_web_get_location(void) {
    char buf[2048];
    int32_t n = grace_web_js_get_location(buf, (int32_t)sizeof(buf));
    if (n <= 0) return nui_strdup("/");
    if (n >= (int32_t)sizeof(buf)) n = (int32_t)sizeof(buf) - 1;
    buf[n] = '\0';
    return nui_strdup(buf);
}

static void nui_web_history_push(const char *url) {
    if (!url || !url[0]) url = "/";
    grace_web_js_history_push(url, (int32_t)strlen(url));
}

static void nui_web_history_replace(const char *url) {
    if (!url || !url[0]) url = "/";
    grace_web_js_history_replace(url, (int32_t)strlen(url));
}

static void nui_web_history_go(int delta) {
    grace_web_js_history_go((int32_t)delta);
}

static void nui_web_set_meta(const char *name, const char *val) {
    if (!name || !name[0]) return;
    if (!val) val = "";
    grace_web_js_set_meta(name, (int32_t)strlen(name), val, (int32_t)strlen(val));
}

static void nui_web_fetch(int32_t req_id, const char *method, const char *url, const char *body, const char *ctype) {
    if (!method || !method[0]) method = "GET";
    if (!url) url = "/";
    if (!body) body = "";
    if (!ctype) ctype = "";
    grace_web_js_fetch(
        req_id,
        method, (int32_t)strlen(method),
        url, (int32_t)strlen(url),
        body, (int32_t)strlen(body),
        ctype, (int32_t)strlen(ctype)
    );
}

static char *nui_web_get_ssr_data(const char *key) {
    if (!key || !key[0]) return nui_strdup("");
    int32_t need = grace_web_js_get_ssr_data(key, (int32_t)strlen(key), NULL, 0);
    if (need <= 0) return nui_strdup("");
    char *buf = (char *)malloc((size_t)need + 1);
    if (!buf) return nui_strdup("");
    int32_t n = grace_web_js_get_ssr_data(key, (int32_t)strlen(key), buf, need + 1);
    if (n < 0) n = 0;
    if (n > need) n = need;
    buf[n] = '\0';
    return buf;
}

static int nui_web_has_ssr_data(const char *key) {
    if (!key || !key[0]) return 0;
    return grace_web_js_has_ssr_data(key, (int32_t)strlen(key)) ? 1 : 0;
}

extern int32_t main(int32_t argc, char **argv);

/* ---------- Binary Patch Stream Writer ---------- */

typedef struct NuiWebBuf {
    uint8_t *data;
    size_t len;
    size_t cap;
} NuiWebBuf;

static NuiWebBuf g_web_buf = { NULL, 0, 0 };
static NuiApp *g_web_app = NULL;
static uint32_t g_web_frame_gen = 0;
static int g_web_viewport_w = 1080;
static int g_web_viewport_h = 720;
static double g_web_viewport_dpr = 1.0;
static int g_web_system_dark = 1;
static int g_web_needs_flush = 0;

static void nui_wb_reserve(size_t extra) {
    if (g_web_buf.len + extra <= g_web_buf.cap) return;
    size_t ncap = g_web_buf.cap ? g_web_buf.cap * 2 : 16384;
    while (ncap < g_web_buf.len + extra) ncap *= 2;
    g_web_buf.data = (uint8_t *)realloc(g_web_buf.data, ncap);
    g_web_buf.cap = ncap;
}

static inline void nui_wb_u8(uint8_t v) {
    nui_wb_reserve(1);
    g_web_buf.data[g_web_buf.len++] = v;
}

static inline void nui_wb_u32(uint32_t v) {
    nui_wb_reserve(4);
    memcpy(g_web_buf.data + g_web_buf.len, &v, 4);
    g_web_buf.len += 4;
}

static inline void nui_wb_i32(int32_t v) {
    nui_wb_reserve(4);
    memcpy(g_web_buf.data + g_web_buf.len, &v, 4);
    g_web_buf.len += 4;
}

static inline void nui_wb_u64(uint64_t v) {
    nui_wb_reserve(8);
    memcpy(g_web_buf.data + g_web_buf.len, &v, 8);
    g_web_buf.len += 8;
}

static inline void nui_wb_f32(float v) {
    nui_wb_reserve(4);
    memcpy(g_web_buf.data + g_web_buf.len, &v, 4);
    g_web_buf.len += 4;
}

static inline void nui_wb_str(const char *s) {
    if (!s || !s[0]) {
        nui_wb_u32(0);
        return;
    }
    uint32_t n = (uint32_t)strlen(s);
    nui_wb_reserve(4 + (size_t)n);
    memcpy(g_web_buf.data + g_web_buf.len, &n, 4);
    memcpy(g_web_buf.data + g_web_buf.len + 4, s, n);
    g_web_buf.len += 4 + (size_t)n;
}

static NuiWindow *nui_web_primary_win(void) {
    if (!g_web_app || g_web_app->win_len <= 0) return NULL;
    for (int i = 0; i < g_web_app->win_len; i++) {
        if (g_web_app->windows[i] && !g_web_app->windows[i]->closed) return g_web_app->windows[i];
    }
    return NULL;
}

static NuiElem *nui_web_find_by_uid(NuiElem *el, uint64_t uid) {
    if (!el) return NULL;
    if (el->uid == uid) return el;
    for (int i = 0; i < el->child_len; i++) {
        NuiElem *found = nui_web_find_by_uid(el->children[i], uid);
        if (found) return found;
    }
    return NULL;
}

static void nui_web_write_elem(NuiElem *el, NuiElem *parent, uint64_t parent_uid, uint32_t child_idx, int dark_now) {
    if (!el) return;
    const NuiStyle *st = &el->style;

    nui_wb_u8(1); /* OP_NODE */
    nui_wb_u64(el->uid);
    nui_wb_u64(parent_uid);
    nui_wb_u32(child_idx);
    nui_wb_u8((uint8_t)el->kind);

    int has_click = (el->kind == NUI_KIND_BUTTON || el->kind == NUI_KIND_LINK ||
                     el->kind == NUI_KIND_SWITCH || el->kind == NUI_KIND_CHECKBOX ||
                     (el->source && (nui_has_fn_prop(el->source, "on_click") || nui_has_fn_prop(el->source, "on_press")))) ? 1 : 0;
    int has_hover = ((el->source && nui_has_fn_prop(el->source, "on_hover")) ||
                     (el->kind == NUI_KIND_LINK && !el->is_external && el->href && el->href[0])) ? 1 : 0;

    uint8_t flags = 0;
    if (el->disabled)       flags |= (1u << 0);
    if (el->checked)        flags |= (1u << 1);
    if (el->is_password)    flags |= (1u << 2);
    if (has_click)          flags |= (1u << 3);
    if (has_hover)          flags |= (1u << 4);
    if (el->is_external)    flags |= (1u << 5);
    if (st->display == NUI_DISPLAY_NONE) flags |= (1u << 6);
    if (st->radius_full)    flags |= (1u << 7);
    nui_wb_u8(flags);

    /* Fallback geometry for Canvas / Switch + scroll + widget normalized value */
    nui_wb_f32((float)el->w);
    nui_wb_f32((float)el->h);
    nui_wb_f32((float)el->scroll_x);
    nui_wb_f32((float)el->scroll_y);
    nui_wb_u32(el->scroll_gen);

    float thumb_val = 0.0f;
    if (el->kind == NUI_KIND_PROGRESS) {
        thumb_val = (float)nui_clampd(el->progress_val, 0.0, 1.0);
    } else if (el->kind == NUI_KIND_SLIDER) {
        double span = el->slider_max - el->slider_min;
        thumb_val = span > 1e-9 ? (float)nui_clampd((el->slider_val - el->slider_min) / span, 0.0, 1.0) : 0.0f;
    } else if (el->kind == NUI_KIND_SWITCH || el->kind == NUI_KIND_CHECKBOX) {
        thumb_val = (float)(el->a_thumb.inited ? el->a_thumb.cur : (el->checked ? 1.0 : 0.0));
    }
    nui_wb_f32(thumb_val);
    nui_wb_f32((float)st->radius);

    /* Emit 100% SSR-identical CSS rules (base + :hover + :active + :focus) */
    char *css_base = NULL, *css_hov = NULL, *css_act = NULL, *css_foc = NULL;
    nui_web_elem_css_parts(el, parent, dark_now, &css_base, &css_hov, &css_act, &css_foc);
    nui_wb_str(css_base);
    nui_wb_str(css_hov);
    nui_wb_str(css_act);
    nui_wb_str(css_foc);
    free(css_base); free(css_hov); free(css_act); free(css_foc);

    /* Semantic HTML tag (matches SSR 1:1) */
    const char *htag = (el->kind == NUI_KIND_CANVAS) ? "canvas" : nui_ssr_html_tag(el);
    nui_wb_str(htag);

    /* Accent color string for Slider / Progress fill */
    char accent_buf[40];
    accent_buf[0] = '\0';
    if ((el->kind == NUI_KIND_SLIDER || el->kind == NUI_KIND_PROGRESS) && st->color.set) {
        GraceStrBuilder *csb = grace_sb_with_capacity(24);
        nui_ssr_push_color(csb, st->color);
        char *cs = grace_html_into_str(csb);
        snprintf(accent_buf, sizeof(accent_buf), "%s", cs);
        free(cs);
    }
    nui_wb_str(accent_buf);

    /* Strings */
    nui_wb_str(el->id);
    nui_wb_str(el->text);
    nui_wb_str(el->value);
    nui_wb_str(el->placeholder);
    nui_wb_str(el->url);
    nui_wb_str(el->html);
    nui_wb_str(el->src);
    nui_wb_str(el->aria_label);

    /* Optional Link metadata */
    if (el->kind == NUI_KIND_LINK) {
        nui_wb_str(el->href);
        nui_wb_str(el->target);
    }

    /* Optional 2D Vector Canvas draw list */
    if (el->kind == NUI_KIND_CANVAS) {
        nui_record_canvas(el);
        nui_wb_u32((uint32_t)el->canvas.cmd_len);
        for (int i = 0; i < el->canvas.cmd_len; i++) {
            const NuiCanvasCmd *cmd = &el->canvas.cmds[i];
            nui_wb_u8((uint8_t)cmd->op);
            nui_wb_f32((float)cmd->a);
            nui_wb_f32((float)cmd->b);
            nui_wb_f32((float)cmd->c);
            nui_wb_f32((float)cmd->d);
            nui_wb_f32((float)cmd->e);
            nui_wb_f32((float)cmd->f);
            nui_wb_f32(cmd->col1.r); nui_wb_f32(cmd->col1.g); nui_wb_f32(cmd->col1.b); nui_wb_f32(cmd->col1.a);
            nui_wb_f32(cmd->col2.r); nui_wb_f32(cmd->col2.g); nui_wb_f32(cmd->col2.b); nui_wb_f32(cmd->col2.a);
            nui_wb_str(cmd->text);
        }
    }

    for (int i = 0; i < el->child_len; i++) {
        nui_web_write_elem(el->children[i], el, el->uid, (uint32_t)i, dark_now);
    }
}

static void nui_web_flush_window(NuiWindow *win) {
    if (!win) return;
    nui_win_prepare_frame(win);
    g_web_needs_flush = 0;
    if (!win->root) return;

    int dark_now = nui_win_effective_dark(win) ? 1 : 0;
    g_web_buf.len = 0;
    g_web_frame_gen++;
    nui_wb_u32(g_web_frame_gen);
    nui_wb_u64(win->root->uid);
    nui_wb_u8((uint8_t)dark_now);
    nui_wb_u8(0); nui_wb_u8(0); nui_wb_u8(0);

    nui_web_write_elem(win->root, NULL, 0, 0, dark_now);
    nui_wb_u8(0); /* OP_END */

    grace_web_js_flush(g_web_buf.data, (int32_t)g_web_buf.len);
}

/* ---------- Platform Hook Implementations (`nui_plat_*`) ---------- */

static const char *nui_plat_name(void) { return "web"; }
static int nui_plat_webview_available(void) { return 1; }

static int nui_plat_app_init(NuiApp *app) {
    g_web_app = app;
    int32_t w = 1080, h = 720, dark = 1;
    double dpr = 1.0;
    grace_web_js_init(&w, &h, &dpr, &dark);
    if (w > 0) g_web_viewport_w = (int)w;
    if (h > 0) g_web_viewport_h = (int)h;
    if (dpr > 0.0) g_web_viewport_dpr = dpr;
    g_web_system_dark = dark ? 1 : 0;
    return 1;
}

static void nui_plat_win_create(NuiWindow *win) {
    if (!win) return;
    win->plat_win = (void *)win;
    if (g_web_viewport_w > 0 && g_web_viewport_h > 0) {
        if (win->width != g_web_viewport_w || win->height != g_web_viewport_h) {
            win->dirty = 1;
            win->layout_dirty = 1;
        }
        win->width = g_web_viewport_w;
        win->height = g_web_viewport_h;
        win->scale = g_web_viewport_dpr;
    }
    if (win->title && win->title[0]) {
        grace_web_js_set_title(win->title, (int32_t)strlen(win->title));
    }
    if (win->description && win->description[0]) {
        nui_web_set_meta("description", win->description);
    }
}

static int nui_plat_app_run(NuiApp *app) {
    g_web_app = app;
    for (int i = 0; i < app->win_len; i++) {
        NuiWindow *win = app->windows[i];
        if (win && !win->closed) {
            nui_plat_win_create(win);
            nui_web_flush_window(win);
            if (nui_count_active_anims(win->root) > 0) {
                grace_web_js_request_frame();
            }
        }
    }
    return 0;
}

static void nui_plat_app_quit(NuiApp *app) {
    if (app) app->running = 0;
}

static int nui_plat_is_dark(NuiApp *app) {
    (void)app;
    g_web_system_dark = grace_web_js_is_dark() ? 1 : 0;
    return g_web_system_dark;
}

static char *nui_plat_clipboard_get(NuiApp *app) {
    return nui_strdup(app && app->headless_clipboard ? app->headless_clipboard : "");
}

static void nui_plat_clipboard_set(NuiApp *app, const char *text) {
    (void)app;
    if (!text) text = "";
    grace_web_js_clipboard_set(text, (int32_t)strlen(text));
}

static int nui_plat_open_url(const char *url) {
    if (!url || !url[0]) return 0;
    return grace_web_js_open_url(url, (int32_t)strlen(url)) ? 1 : 0;
}

static void nui_plat_win_update_meta(NuiWindow *win) {
    if (!win) return;
    if (win->title && win->title[0]) {
        grace_web_js_set_title(win->title, (int32_t)strlen(win->title));
    }
    if (win->description && win->description[0]) {
        nui_web_set_meta("description", win->description);
    }
    g_web_needs_flush = 1;
    grace_web_js_request_frame();
}

static void nui_plat_win_request_redraw(NuiWindow *win) {
    (void)win;
    g_web_needs_flush = 1;
    grace_web_js_request_frame();
}

static void nui_plat_win_ensure_anim(NuiWindow *win) {
    (void)win;
    grace_web_js_request_frame();
}

static void nui_plat_win_close(NuiWindow *win) {
    if (win) win->closed = 1;
}

static void nui_plat_win_sync_natives(NuiWindow *win) {
    (void)win;
}

static void nui_plat_destroy_native(NuiWindow *win, NuiElem *el) {
    (void)win; (void)el;
}

static void nui_plat_measure_text(NuiWindow *win, const char *text, double font_size, int weight, int mono, double letter_spacing, double line_height, double max_w, double *out_w, double *out_h) {
    (void)win;
    if (!text || !text[0]) {
        double lh_mul = line_height > 0.0 ? line_height : (font_size >= 48.0 ? 1.04 : 1.35);
        if (out_w) *out_w = 0.0;
        if (out_h) *out_h = font_size * lh_mul;
        return;
    }
    double w = 0.0, h = 0.0;
    grace_web_js_measure_text(text, (int32_t)strlen(text), font_size, (int32_t)weight, mono ? 1 : 0, letter_spacing, line_height, max_w, &w, &h);
    if (out_w) *out_w = w;
    if (out_h) *out_h = h;
}

static void nui_plat_webview_cmd(NuiWindow *win, NuiElem *el, int cmd, const char *a, const char *b) {
    (void)win;
    if (!el) return;
    const char *sa = a ? a : "";
    const char *sb = b ? b : "";
    uint32_t lo = (uint32_t)(el->uid & 0xFFFFFFFFu);
    uint32_t hi = (uint32_t)(el->uid >> 32);
    grace_web_js_webview_cmd(lo, hi, (int32_t)cmd, sa, (int32_t)strlen(sa), sb, (int32_t)strlen(sb));
}

static char *nui_plat_file_dialog(NuiWindow *win, int save_mode, const char *title, const char *arg) {
    (void)win; (void)save_mode; (void)title; (void)arg;
    return nui_strdup("");
}

static int nui_plat_win_screenshot(NuiWindow *win, const char *path) {
    (void)win; (void)path;
    return 0;
}

static void nui_plat_schedule_timer(NuiApp *app, NuiTimer *t) {
    (void)app;
    if (!t || t->cancelled) return;
    t->plat_handle = (void *)(uintptr_t)t->id;
    grace_web_js_timer_set((int32_t)t->id, (int32_t)t->interval_ms, t->repeating ? 1 : 0);
}

static void nui_plat_cancel_timer(NuiApp *app, NuiTimer *t) {
    (void)app;
    if (!t) return;
    grace_web_js_timer_cancel((int32_t)t->id);
    t->plat_handle = NULL;
}

/* ---------- Exports Invoked by the Browser Host ---------- */

__attribute__((export_name("grace_web_alloc")))
void *grace_web_alloc(int32_t n) {
    return malloc((size_t)(n > 0 ? n : 1));
}

__attribute__((export_name("grace_web_free")))
void grace_web_free(void *p) {
    free(p);
}

__attribute__((export_name("grace_web_start")))
int32_t grace_web_start(void) {
    return main(0, NULL);
}

__attribute__((export_name("grace_web_frame")))
int32_t grace_web_frame(double dt_ms) {
    NuiWindow *win = nui_web_primary_win();
    if (!win) return 0;
    int anim_active = nui_win_tick_animations(win, dt_ms > 0.0 ? dt_ms : 16.0);
    if (g_web_needs_flush || anim_active || win->dirty || win->layout_dirty) {
        nui_web_flush_window(win);
    }
    return (anim_active || g_web_needs_flush || nui_count_active_anims(win->root) > 0) ? 1 : 0;
}

__attribute__((export_name("grace_web_resize")))
void grace_web_resize(int32_t w, int32_t h, double dpr) {
    if (w > 0) g_web_viewport_w = (int)w;
    if (h > 0) g_web_viewport_h = (int)h;
    if (dpr > 0.0) g_web_viewport_dpr = dpr;
    NuiWindow *win = nui_web_primary_win();
    if (!win) return;
    if (win->width != g_web_viewport_w || win->height != g_web_viewport_h) {
        win->dirty = 1;
    }
    win->width = g_web_viewport_w;
    win->height = g_web_viewport_h;
    win->scale = g_web_viewport_dpr;
    win->layout_dirty = 1;
    nui_web_flush_window(win);
}

__attribute__((export_name("grace_web_pointer")))
void grace_web_pointer(int32_t kind, double x, double y) {
    NuiWindow *win = nui_web_primary_win();
    if (!win) return;
    if (kind == 0)      nui_dispatch_hover(win, x, y);
    else if (kind == 1) nui_dispatch_pointer_down(win, x, y);
    else if (kind == 2) (void)nui_dispatch_pointer_up(win, x, y);
    if (g_web_needs_flush || win->dirty || win->layout_dirty) {
        nui_web_flush_window(win);
    }
    if (nui_count_active_anims(win->root) > 0) grace_web_js_request_frame();
}

__attribute__((export_name("grace_web_scroll")))
void grace_web_scroll(uint32_t uid_lo, uint32_t uid_hi, double sx, double sy) {
    NuiWindow *win = nui_web_primary_win();
    if (!win || !win->root) return;
    uint64_t uid = ((uint64_t)uid_hi << 32) | (uint64_t)uid_lo;
    NuiElem *el = nui_web_find_by_uid(win->root, uid);
    if (!el) return;
    double max_sx = nui_fmaxd(0.0, el->content_w - el->w);
    double max_sy = nui_fmaxd(0.0, el->content_h - el->h);
    el->scroll_x = nui_clampd(sx, 0.0, max_sx);
    el->scroll_y = nui_clampd(sy, 0.0, max_sy);
    nui_win_perform_layout(win);
    if (el->source && nui_has_fn_prop(el->source, "on_scroll")) {
        nui_call_fn_prop(el->source, "on_scroll", nui_f64_to_bits(el->scroll_y));
        if (win->dirty) nui_web_flush_window(win);
    }
}

__attribute__((export_name("grace_web_focus")))
void grace_web_focus(uint32_t uid_lo, uint32_t uid_hi, int32_t focused) {
    NuiWindow *win = nui_web_primary_win();
    if (!win || !win->root) return;
    uint64_t uid = ((uint64_t)uid_hi << 32) | (uint64_t)uid_lo;
    NuiElem *el = nui_web_find_by_uid(win->root, uid);
    if (focused) {
        if (win->focused_el && win->focused_el != el) {
            win->focused_el->focused = 0;
            nui_resolve_elem_style(win, win->focused_el, win->focused_el->parent ? &win->focused_el->parent->style : NULL);
        }
        win->focused_el = el;
        if (el) {
            el->focused = 1;
            nui_resolve_elem_style(win, el, el->parent ? &el->parent->style : NULL);
        }
    } else if (el && win->focused_el == el) {
        el->focused = 0;
        win->focused_el = NULL;
        nui_resolve_elem_style(win, el, el->parent ? &el->parent->style : NULL);
    }
    nui_web_flush_window(win);
    if (nui_count_active_anims(win->root) > 0) grace_web_js_request_frame();
}

__attribute__((export_name("grace_web_input")))
void grace_web_input(uint32_t uid_lo, uint32_t uid_hi, const char *ptr, int32_t len) {
    NuiWindow *win = nui_web_primary_win();
    if (!win || !win->root) return;
    uint64_t uid = ((uint64_t)uid_hi << 32) | (uint64_t)uid_lo;
    NuiElem *el = nui_web_find_by_uid(win->root, uid);
    if (!el) return;
    size_t n = len > 0 ? (size_t)len : 0;
    char *s = (char *)malloc(n + 1);
    if (n > 0 && ptr) memcpy(s, ptr, n);
    s[n] = '\0';
    nui_dispatch_input_change(win, el, s);
    free(s);
    if (g_web_needs_flush || win->dirty || win->layout_dirty) nui_web_flush_window(win);
}

__attribute__((export_name("grace_web_submit")))
void grace_web_submit(uint32_t uid_lo, uint32_t uid_hi) {
    NuiWindow *win = nui_web_primary_win();
    if (!win || !win->root) return;
    uint64_t uid = ((uint64_t)uid_hi << 32) | (uint64_t)uid_lo;
    NuiElem *el = nui_web_find_by_uid(win->root, uid);
    if (!el) return;
    nui_dispatch_input_submit(win, el);
    if (g_web_needs_flush || win->dirty || win->layout_dirty) nui_web_flush_window(win);
}

__attribute__((export_name("grace_web_key")))
void grace_web_key(const char *kptr, int32_t klen, const char *tptr, int32_t tlen, int32_t mods, int32_t is_down) {
    NuiWindow *win = nui_web_primary_win();
    if (!win) return;
    size_t kn = klen > 0 ? (size_t)klen : 0;
    size_t tn = tlen > 0 ? (size_t)tlen : 0;
    char *ks = (char *)malloc(kn + 1);
    char *ts = (char *)malloc(tn + 1);
    if (kn > 0 && kptr) memcpy(ks, kptr, kn);
    ks[kn] = '\0';
    if (tn > 0 && tptr) memcpy(ts, tptr, tn);
    ts[tn] = '\0';
    nui_dispatch_key(win, ks, ts, (int64_t)mods, is_down ? 1 : 0);
    free(ks);
    free(ts);
    if (g_web_needs_flush || win->dirty || win->layout_dirty) nui_web_flush_window(win);
    if (nui_count_active_anims(win->root) > 0) grace_web_js_request_frame();
}

__attribute__((export_name("grace_web_webview_msg")))
void grace_web_webview_msg(uint32_t uid_lo, uint32_t uid_hi, const char *ptr, int32_t len) {
    NuiWindow *win = nui_web_primary_win();
    if (!win || !win->root) return;
    uint64_t uid = ((uint64_t)uid_hi << 32) | (uint64_t)uid_lo;
    NuiElem *el = nui_web_find_by_uid(win->root, uid);
    if (!el) return;
    size_t n = len > 0 ? (size_t)len : 0;
    char *s = (char *)malloc(n + 1);
    if (n > 0 && ptr) memcpy(s, ptr, n);
    s[n] = '\0';
    nui_dispatch_webview_message(win, el, s);
    free(s);
    if (g_web_needs_flush || win->dirty || win->layout_dirty) nui_web_flush_window(win);
}

__attribute__((export_name("grace_web_timer")))
void grace_web_timer(int32_t id) {
    if (!g_web_app) return;
    for (int i = 0; i < g_web_app->timer_len; i++) {
        NuiTimer *t = g_web_app->timers[i];
        if (t && !t->cancelled && (int32_t)t->id == id) {
            if (!t->repeating) {
                t->cancelled = 1;
                t->plat_handle = NULL;
            }
            nui_call_closure0(t->cb);
            break;
        }
    }
    NuiWindow *win = nui_web_primary_win();
    if (win && (g_web_needs_flush || win->dirty || win->layout_dirty)) {
        nui_web_flush_window(win);
    }
    if (win && nui_count_active_anims(win->root) > 0) grace_web_js_request_frame();
}

__attribute__((export_name("grace_web_theme_changed")))
void grace_web_theme_changed(int32_t is_dark) {
    g_web_system_dark = is_dark ? 1 : 0;
    NuiWindow *win = nui_web_primary_win();
    if (!win) return;
    if (win->theme_override == 0 && (!win->app || win->app->theme_override == 0)) {
        if (win->root) nui_resolve_tree_styles(win, win->root, NULL);
        nui_web_flush_window(win);
    }
}

__attribute__((export_name("grace_web_popstate")))
void grace_web_popstate(const char *ptr, int32_t len) {
    NuiWindow *win = nui_web_primary_win();
    NuiRouter *r = (win && win->router) ? win->router : (g_web_app && g_web_app->router ? g_web_app->router : g_nui_active_router);
    if (!r) return;
    size_t n = len > 0 ? (size_t)len : 0;
    char *s = (char *)malloc(n + 1);
    if (n > 0 && ptr) memcpy(s, ptr, n);
    s[n] = '\0';
    nui_router_apply(r, s, 0);
    free(s);
    if (win && (g_web_needs_flush || win->dirty || win->layout_dirty)) {
        nui_web_flush_window(win);
    }
    if (win && nui_count_active_anims(win->root) > 0) grace_web_js_request_frame();
}

__attribute__((export_name("grace_web_click_uid")))
void grace_web_click_uid(uint32_t uid_lo, uint32_t uid_hi) {
    NuiWindow *win = nui_web_primary_win();
    if (!win || !win->root) return;
    uint64_t uid = ((uint64_t)uid_hi << 32) | (uint64_t)uid_lo;
    NuiElem *el = nui_web_find_by_uid(win->root, uid);
    if (!el) return;
    double cx = el->abs_x + el->w * 0.5;
    double cy = el->abs_y + el->h * 0.5;
    (void)nui_dispatch_activate_target(win, el, cx, cy);
    if (g_web_needs_flush || win->dirty || win->layout_dirty) {
        nui_web_flush_window(win);
    }
    if (nui_count_active_anims(win->root) > 0) grace_web_js_request_frame();
}

__attribute__((export_name("grace_web_hover_uid")))
void grace_web_hover_uid(uint32_t uid_lo, uint32_t uid_hi, int32_t entered) {
    NuiWindow *win = nui_web_primary_win();
    if (!win || !win->root) return;
    uint64_t uid = ((uint64_t)uid_hi << 32) | (uint64_t)uid_lo;
    NuiElem *el = nui_web_find_by_uid(win->root, uid);
    if (!el) return;
    el->hovered = entered ? 1 : 0;
    if (el->source && nui_has_fn_prop(el->source, "on_hover")) {
        nui_call_fn_prop(el->source, "on_hover", entered ? 1 : 0);
    }
    if (entered && el->kind == NUI_KIND_LINK && !el->is_external && el->href && el->href[0]) {
        NuiRouter *lr = win->router ? win->router : (win->app && win->app->router ? win->app->router : g_nui_active_router);
        if (lr && lr->root_route && lr->preload_mode == 1) {
            const char *pl = el->source ? nui_node_prop_ref(el->source, "preload") : NULL;
            if (!pl || strcmp(pl, "off") != 0) grace_nui_router_preload(lr, el->href);
        }
    }
    if (g_web_needs_flush || win->dirty || win->layout_dirty) {
        nui_web_flush_window(win);
    }
    if (nui_count_active_anims(win->root) > 0) grace_web_js_request_frame();
}

__attribute__((export_name("grace_web_slide_uid")))
void grace_web_slide_uid(uint32_t uid_lo, uint32_t uid_hi, double t) {
    NuiWindow *win = nui_web_primary_win();
    if (!win || !win->root) return;
    uint64_t uid = ((uint64_t)uid_hi << 32) | (uint64_t)uid_lo;
    NuiElem *el = nui_web_find_by_uid(win->root, uid);
    if (!el || el->kind != NUI_KIND_SLIDER) return;
    double tc = nui_clampd(t, 0.0, 1.0);
    double v = el->slider_min + tc * (el->slider_max - el->slider_min);
    el->slider_val = v;
    el->a_thumb.cur = tc;
    el->a_thumb.target = tc;
    el->a_thumb.inited = 1;
    if (el->source && nui_has_fn_prop(el->source, "on_slide")) {
        nui_call_fn_prop(el->source, "on_slide", nui_f64_to_bits(v));
    }
    if (win->dirty && win->render_cb) nui_win_rebuild(win);
    nui_web_flush_window(win);
}

__attribute__((export_name("grace_web_canvas_resize")))
void grace_web_canvas_resize(uint32_t uid_lo, uint32_t uid_hi, double w, double h) {
    NuiWindow *win = nui_web_primary_win();
    if (!win || !win->root || w <= 1.0 || h <= 1.0) return;
    uint64_t uid = ((uint64_t)uid_hi << 32) | (uint64_t)uid_lo;
    NuiElem *el = nui_web_find_by_uid(win->root, uid);
    if (!el || el->kind != NUI_KIND_CANVAS) return;
    if (nui_fabsd(el->w - w) < 1.5 && nui_fabsd(el->h - h) < 1.5) return;
    el->w = w;
    el->h = h;
    nui_web_flush_window(win);
}

__attribute__((export_name("grace_web_fetch_done")))
void grace_web_fetch_done(int32_t req_id, int32_t status, const char *ptr, int32_t len) {
    size_t n = len > 0 ? (size_t)len : 0;
    char *body = (char *)malloc(n + 1);
    if (n > 0 && ptr) memcpy(body, ptr, n);
    body[n] = '\0';
    nui_app_deliver_fetch(g_web_app ? g_web_app : g_nui_active_app, (int64_t)req_id, (int64_t)status, body);
    free(body);
    NuiWindow *win = nui_web_primary_win();
    if (win && (g_web_needs_flush || win->dirty || win->layout_dirty)) {
        nui_web_flush_window(win);
    }
    if (win && nui_count_active_anims(win->root) > 0) grace_web_js_request_frame();
}

#endif /* __wasm__ */
