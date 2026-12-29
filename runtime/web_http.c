/* ============================================================================
 * Grace Standard Library Web & HTTP Native Runtime (`std.web`, `std.http`, `std.fs`)
 * ============================================================================
 * - Zero-churn auto-XSS-escaped Html builder (`GraceHtml`)
 * - Fast HTML/Attr escaper, CSS minifier, Grace lexical syntax highlighter
 * - CommonMark/GFM Markdown -> semantic HTML renderer (headings, tables, lists, code)
 * - Ultra-compact (~3 KiB) zero-dependency `<grace-island>` WASM hydration runtime
 * - Native POSIX HTTP/1.1 multi-route + static file server (`GraceHttpServer`)
 */

/* Socket types & helpers (`grace_sock_t`, `grace_net_init`, etc.) are provided by `runtime/net_io.c`. */

/* ---------- Extended FS helpers (`mkdir_all`, `copy_file`) ---------- */

int64_t grace_fs_mkdir_all(const char *path) {
    if (!path || !path[0]) return 0;
    size_t len = strlen(path);
    char *tmp = (char *)malloc(len + 2);
    if (!tmp) return 0;
    memcpy(tmp, path, len + 1);
    while (len > 1 && (tmp[len - 1] == '/' || tmp[len - 1] == '\\')) {
        if (len == 3 && tmp[1] == ':') break;
        tmp[--len] = '\0';
    }
    size_t start = 1;
#ifdef _WIN32
    if (len >= 2 && tmp[1] == ':') start = 3;
#endif
    for (size_t i = start; i < len; i++) {
        if (tmp[i] == '/' || tmp[i] == '\\') {
            char saved = tmp[i];
            tmp[i] = '\0';
#ifdef _WIN32
            if (_mkdir(tmp) != 0 && errno != EEXIST) { free(tmp); return 0; }
#else
            if (mkdir(tmp, 0755) != 0 && errno != EEXIST) { free(tmp); return 0; }
#endif
            tmp[i] = saved;
        }
    }
#ifdef _WIN32
    int ok = (_mkdir(tmp) == 0 || errno == EEXIST) ? 1 : 0;
#else
    int ok = (mkdir(tmp, 0755) == 0 || errno == EEXIST) ? 1 : 0;
#endif
    free(tmp);
    return ok;
}

int64_t grace_fs_copy_file(const char *src, const char *dst) {
    if (!src || !dst) return 0;
    FILE *in_f = fopen(src, "rb");
    if (!in_f) return 0;
    FILE *out_f = fopen(dst, "wb");
    if (!out_f) { fclose(in_f); return 0; }
    uint8_t buf[65536];
    int64_t ok = 1;
    while (1) {
        size_t n = fread(buf, 1, sizeof(buf), in_f);
        if (n == 0) {
            if (ferror(in_f)) ok = 0;
            break;
        }
        if (fwrite(buf, 1, n, out_f) != n) { ok = 0; break; }
    }
    fclose(in_f);
    fclose(out_f);
    return ok;
}

/* ---------- Auto-XSS-Escaped HTML Builder (`Html`) ---------- */

typedef GraceStrBuilder GraceHtml;

static void grace_sb_push_escaped_html(GraceStrBuilder *sb, const char *s, size_t len) {
    if (!sb || !s || len == 0) return;
    size_t start = 0;
    for (size_t i = 0; i < len; i++) {
        const char *rep = NULL;
        size_t rlen = 0;
        switch (s[i]) {
            case '&':  rep = "&amp;";  rlen = 5; break;
            case '<':  rep = "&lt;";   rlen = 4; break;
            case '>':  rep = "&gt;";   rlen = 4; break;
            case '"':  rep = "&quot;"; rlen = 6; break;
            case '\'': rep = "&#39;";  rlen = 5; break;
            default: break;
        }
        if (rep) {
            if (i > start) grace_sb_push_mem(sb, s + start, i - start);
            grace_sb_push_mem(sb, rep, rlen);
            start = i + 1;
        }
    }
    if (len > start) grace_sb_push_mem(sb, s + start, len - start);
}

GraceHtml *grace_html_new(void) { return grace_sb_with_capacity(256); }
GraceHtml *grace_html_with_capacity(int64_t cap) { return grace_sb_with_capacity(cap > 0 ? cap : 256); }
void grace_html_free(GraceHtml *h) { grace_sb_free(h); }
int64_t grace_html_len(GraceHtml *h) { return grace_sb_len(h); }
void grace_html_clear(GraceHtml *h) { grace_sb_clear(h); }
char *grace_html_finish(GraceHtml *h) { return grace_sb_finish(h); }

char *grace_html_into_str(GraceHtml *h) {
    if (!h) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    if (!h->data) { free(h); char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    if (h->len + 1 > h->cap) {
        grace_sb_push_byte(h, '\0');
        h->len--;
    } else {
        h->data[h->len] = '\0';
    }
    char *out = (char *)h->data;
    free(h);
    return out;
}

void grace_html_raw(GraceHtml *h, const char *s) {
    if (h && s) grace_sb_push_str(h, s);
}

void grace_html_raw_len(GraceHtml *h, const char *s, int64_t len) {
    if (h && s && len > 0) grace_sb_push_mem(h, s, (size_t)len);
}

void grace_html_text(GraceHtml *h, const char *s) {
    if (h && s) grace_sb_push_escaped_html(h, s, strlen(s));
}

void grace_html_i64(GraceHtml *h, int64_t v) {
    if (h) grace_sb_push_i64(h, v);
}

void grace_html_bool(GraceHtml *h, int64_t v) {
    if (!h) return;
    if (v) grace_sb_push_mem(h, "true", 4);
    else grace_sb_push_mem(h, "false", 5);
}

/* ---------- Declarative Native UI Retained Tree (`UiNode`, `ui { ... }`) ---------- */

typedef struct GraceUiProp {
    char *key;
    char *val;
} GraceUiProp;

typedef struct GraceUiFnProp {
    char *key;
    GraceClosure *closure;
    int64_t arity;
} GraceUiFnProp;

typedef struct GraceUiNode {
    int64_t rc;
    char *tag;
    char *id;
    char *cls;
    char *text;
    GraceUiProp *props;
    int64_t prop_len;
    int64_t prop_cap;
    GraceUiFnProp *fn_props;
    int64_t fn_prop_len;
    int64_t fn_prop_cap;
    void *style;
    struct GraceUiNode **children;
    int64_t child_len;
    int64_t child_cap;
} GraceUiNode;

static char *grace_ui_strdup(const char *s) {
    if (!s) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    size_t n = strlen(s);
    char *out = (char *)malloc(n + 1);
    memcpy(out, s, n + 1);
    return out;
}

GraceUiNode *grace_ui_elem(const char *tag, const char *id, const char *cls) {
    GraceUiNode *n = (GraceUiNode *)calloc(1, sizeof(GraceUiNode));
    n->rc = 1;
    n->tag = grace_ui_strdup(tag ? tag : "div");
    n->id = grace_ui_strdup(id ? id : "");
    n->cls = grace_ui_strdup(cls ? cls : "");
    n->text = grace_ui_strdup("");
    return n;
}

GraceUiNode *grace_ui_fragment(void) {
    return grace_ui_elem("fragment", "", "");
}

GraceUiNode *grace_ui_text_node(const char *text) {
    GraceUiNode *n = grace_ui_elem("#text", "", "");
    free(n->text);
    n->text = grace_ui_strdup(text ? text : "");
    return n;
}

GraceUiNode *grace_ui_retain(GraceUiNode *n) {
    if (n) n->rc++;
    return n;
}

void grace_ui_free(GraceUiNode *n) {
    if (!n) return;
    if (--n->rc > 0) return;
    free(n->tag);
    free(n->id);
    free(n->cls);
    free(n->text);
    for (int64_t i = 0; i < n->prop_len; i++) {
        free(n->props[i].key);
        free(n->props[i].val);
    }
    free(n->props);
    for (int64_t i = 0; i < n->fn_prop_len; i++) {
        free(n->fn_props[i].key);
    }
    free(n->fn_props);
    for (int64_t i = 0; i < n->child_len; i++) {
        grace_ui_free(n->children[i]);
    }
    free(n->children);
    free(n);
}

void grace_ui_set_prop_str(GraceUiNode *n, const char *key, const char *val) {
    if (!n || !key) return;
    const char *v = val ? val : "";
    if (strcmp(key, "id") == 0) {
        free(n->id);
        n->id = grace_ui_strdup(v);
        return;
    }
    if (strcmp(key, "class") == 0) {
        if (n->cls && n->cls[0] && v[0]) {
            size_t a = strlen(n->cls), b = strlen(v);
            char *m = (char *)malloc(a + 1 + b + 1);
            memcpy(m, n->cls, a);
            m[a] = ' ';
            memcpy(m + a + 1, v, b + 1);
            free(n->cls);
            n->cls = m;
        } else if (v[0]) {
            free(n->cls);
            n->cls = grace_ui_strdup(v);
        }
        return;
    }
    for (int64_t i = 0; i < n->prop_len; i++) {
        if (strcmp(n->props[i].key, key) == 0) {
            free(n->props[i].val);
            n->props[i].val = grace_ui_strdup(v);
            return;
        }
    }
    if (n->prop_len >= n->prop_cap) {
        n->prop_cap = n->prop_cap ? n->prop_cap * 2 : 4;
        n->props = (GraceUiProp *)realloc(n->props, (size_t)n->prop_cap * sizeof(GraceUiProp));
    }
    n->props[n->prop_len].key = grace_ui_strdup(key);
    n->props[n->prop_len].val = grace_ui_strdup(v);
    n->prop_len++;
}

void grace_ui_set_prop_i64(GraceUiNode *n, const char *key, int64_t val) {
    char buf[32];
    snprintf(buf, sizeof(buf), "%lld", (long long)val);
    grace_ui_set_prop_str(n, key, buf);
}

void grace_ui_set_prop_bool(GraceUiNode *n, const char *key, int64_t val) {
    if (val) grace_ui_set_prop_str(n, key, "true");
}

void grace_ui_set_prop_f64(GraceUiNode *n, const char *key, int64_t f64_bits) {
    double d = 0.0;
    memcpy(&d, &f64_bits, sizeof(double));
    char buf[64];
    snprintf(buf, sizeof(buf), "%.6g", d);
    grace_ui_set_prop_str(n, key, buf);
}

void grace_ui_set_prop_fn(GraceUiNode *n, const char *key, int64_t closure_i64, int64_t arity) {
    if (!n || !key || !closure_i64) return;
    GraceClosure *cl = (GraceClosure *)(uintptr_t)closure_i64;
    for (int64_t i = 0; i < n->fn_prop_len; i++) {
        if (strcmp(n->fn_props[i].key, key) == 0) {
            n->fn_props[i].closure = cl;
            n->fn_props[i].arity = arity;
            return;
        }
    }
    if (n->fn_prop_len >= n->fn_prop_cap) {
        n->fn_prop_cap = n->fn_prop_cap ? n->fn_prop_cap * 2 : 4;
        n->fn_props = (GraceUiFnProp *)realloc(
            n->fn_props, (size_t)n->fn_prop_cap * sizeof(GraceUiFnProp)
        );
    }
    n->fn_props[n->fn_prop_len].key = grace_ui_strdup(key);
    n->fn_props[n->fn_prop_len].closure = cl;
    n->fn_props[n->fn_prop_len].arity = arity;
    n->fn_prop_len++;
}

int64_t grace_ui_prop_f64(GraceUiNode *n, const char *key, int64_t def_bits) {
    double d = 0.0;
    memcpy(&d, &def_bits, sizeof(double));
    if (n && key) {
        for (int64_t i = 0; i < n->prop_len; i++) {
            if (strcmp(n->props[i].key, key) == 0 && n->props[i].val) {
                char *end = NULL;
                double parsed = strtod(n->props[i].val, &end);
                if (end != n->props[i].val) d = parsed;
                break;
            }
        }
    }
    int64_t out = 0;
    memcpy(&out, &d, sizeof(double));
    return out;
}

void grace_ui_set_style(GraceUiNode *n, void *style) {
    if (n) n->style = style;
}

void grace_ui_append_child(GraceUiNode *parent, GraceUiNode *child) {
    if (!parent || !child) return;
    if (strcmp(child->tag, "fragment") == 0 && child->id[0] == '\0' && child->cls[0] == '\0') {
        for (int64_t i = 0; i < child->child_len; i++) {
            grace_ui_append_child(parent, child->children[i]);
        }
        return;
    }
    if (parent->child_len >= parent->child_cap) {
        parent->child_cap = parent->child_cap ? parent->child_cap * 2 : 4;
        parent->children = (GraceUiNode **)realloc(
            parent->children, (size_t)parent->child_cap * sizeof(GraceUiNode *)
        );
    }
    parent->children[parent->child_len++] = grace_ui_retain(child);
}

void grace_ui_append_text(GraceUiNode *parent, const char *s) {
    if (!parent || !s || !s[0]) return;
    GraceUiNode *tn = grace_ui_text_node(s);
    grace_ui_append_child(parent, tn);
    grace_ui_free(tn);
}

void grace_ui_append_i64(GraceUiNode *parent, int64_t v) {
    char buf[32];
    snprintf(buf, sizeof(buf), "%lld", (long long)v);
    grace_ui_append_text(parent, buf);
}

void grace_ui_append_bool(GraceUiNode *parent, int64_t v) {
    grace_ui_append_text(parent, v ? "true" : "false");
}

char *grace_ui_tag(GraceUiNode *n) { return grace_ui_strdup(n ? n->tag : ""); }
char *grace_ui_id(GraceUiNode *n) { return grace_ui_strdup(n ? n->id : ""); }
char *grace_ui_class(GraceUiNode *n) { return grace_ui_strdup(n ? n->cls : ""); }

static void grace_ui_collect_text(GraceUiNode *n, GraceStrBuilder *sb) {
    if (!n) return;
    if (n->text && n->text[0]) grace_sb_push_str(sb, n->text);
    for (int64_t i = 0; i < n->child_len; i++) {
        grace_ui_collect_text(n->children[i], sb);
    }
}

char *grace_ui_text(GraceUiNode *n) {
    GraceStrBuilder *sb = grace_sb_with_capacity(64);
    grace_ui_collect_text(n, sb);
    return grace_html_into_str(sb);
}

char *grace_ui_prop(GraceUiNode *n, const char *key) {
    if (!n || !key) return grace_ui_strdup("");
    if (strcmp(key, "id") == 0) return grace_ui_strdup(n->id);
    if (strcmp(key, "class") == 0) return grace_ui_strdup(n->cls);
    for (int64_t i = 0; i < n->prop_len; i++) {
        if (strcmp(n->props[i].key, key) == 0) return grace_ui_strdup(n->props[i].val);
    }
    return grace_ui_strdup("");
}

int64_t grace_ui_has_prop(GraceUiNode *n, const char *key) {
    if (!n || !key) return 0;
    if (strcmp(key, "id") == 0) return n->id[0] != '\0';
    if (strcmp(key, "class") == 0) return n->cls[0] != '\0';
    for (int64_t i = 0; i < n->prop_len; i++) {
        if (strcmp(n->props[i].key, key) == 0) return 1;
    }
    return 0;
}

int64_t grace_ui_child_count(GraceUiNode *n) { return n ? n->child_len : 0; }

GraceUiNode *grace_ui_child(GraceUiNode *n, int64_t idx) {
    if (!n || idx < 0 || idx >= n->child_len) return grace_ui_fragment();
    return grace_ui_retain(n->children[idx]);
}

static GraceUiNode *grace_ui_find_id_rec(GraceUiNode *n, const char *id) {
    if (!n || !id) return NULL;
    if (n->id && strcmp(n->id, id) == 0) return n;
    for (int64_t i = 0; i < n->child_len; i++) {
        GraceUiNode *found = grace_ui_find_id_rec(n->children[i], id);
        if (found) return found;
    }
    return NULL;
}

GraceUiNode *grace_ui_find_id(GraceUiNode *n, const char *id) {
    GraceUiNode *found = grace_ui_find_id_rec(n, id);
    return found ? grace_ui_retain(found) : grace_ui_fragment();
}

static void grace_ui_push_json_str(GraceStrBuilder *sb, const char *s) {
    grace_sb_push_byte(sb, '"');
    if (s) {
        for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
            if (*p == '"') grace_sb_push_mem(sb, "\\\"", 2);
            else if (*p == '\\') grace_sb_push_mem(sb, "\\\\", 2);
            else if (*p == '\n') grace_sb_push_mem(sb, "\\n", 2);
            else if (*p == '\r') grace_sb_push_mem(sb, "\\r", 2);
            else if (*p == '\t') grace_sb_push_mem(sb, "\\t", 2);
            else grace_sb_push_byte(sb, (char)*p);
        }
    }
    grace_sb_push_byte(sb, '"');
}

static void grace_ui_write_json(GraceUiNode *n, GraceStrBuilder *sb) {
    if (!n) { grace_sb_push_mem(sb, "null", 4); return; }
    if (strcmp(n->tag, "#text") == 0) {
        grace_sb_push_mem(sb, "{\"text\":", 8);
        grace_ui_push_json_str(sb, n->text);
        grace_sb_push_byte(sb, '}');
        return;
    }
    grace_sb_push_mem(sb, "{\"tag\":", 7);
    grace_ui_push_json_str(sb, n->tag);
    if (n->id[0]) {
        grace_sb_push_mem(sb, ",\"id\":", 6);
        grace_ui_push_json_str(sb, n->id);
    }
    if (n->cls[0]) {
        grace_sb_push_mem(sb, ",\"class\":", 9);
        grace_ui_push_json_str(sb, n->cls);
    }
    if (n->prop_len > 0) {
        grace_sb_push_mem(sb, ",\"props\":{", 10);
        for (int64_t i = 0; i < n->prop_len; i++) {
            if (i > 0) grace_sb_push_byte(sb, ',');
            grace_ui_push_json_str(sb, n->props[i].key);
            grace_sb_push_byte(sb, ':');
            grace_ui_push_json_str(sb, n->props[i].val);
        }
        grace_sb_push_byte(sb, '}');
    }
    if (n->child_len > 0) {
        grace_sb_push_mem(sb, ",\"children\":[", 13);
        for (int64_t i = 0; i < n->child_len; i++) {
            if (i > 0) grace_sb_push_byte(sb, ',');
            grace_ui_write_json(n->children[i], sb);
        }
        grace_sb_push_byte(sb, ']');
    }
    grace_sb_push_byte(sb, '}');
}

char *grace_ui_to_json(GraceUiNode *n) {
    GraceStrBuilder *sb = grace_sb_with_capacity(256);
    grace_ui_write_json(n, sb);
    return grace_html_into_str(sb);
}

static void grace_ui_write_html(GraceUiNode *n, GraceStrBuilder *sb) {
    if (!n) return;
    if (strcmp(n->tag, "#text") == 0) {
        grace_sb_push_escaped_html(sb, n->text, strlen(n->text));
        return;
    }
    int is_frag = (strcmp(n->tag, "fragment") == 0);
    if (!is_frag) {
        grace_sb_push_byte(sb, '<');
        grace_sb_push_str(sb, n->tag);
        if (n->id[0]) {
            grace_sb_push_mem(sb, " id=\"", 5);
            grace_sb_push_escaped_html(sb, n->id, strlen(n->id));
            grace_sb_push_byte(sb, '"');
        }
        if (n->cls[0]) {
            grace_sb_push_mem(sb, " class=\"", 8);
            grace_sb_push_escaped_html(sb, n->cls, strlen(n->cls));
            grace_sb_push_byte(sb, '"');
        }
        for (int64_t i = 0; i < n->prop_len; i++) {
            grace_sb_push_byte(sb, ' ');
            grace_sb_push_str(sb, n->props[i].key);
            grace_sb_push_mem(sb, "=\"", 2);
            grace_sb_push_escaped_html(sb, n->props[i].val, strlen(n->props[i].val));
            grace_sb_push_byte(sb, '"');
        }
        grace_sb_push_byte(sb, '>');
    }
    for (int64_t i = 0; i < n->child_len; i++) {
        grace_ui_write_html(n->children[i], sb);
    }
    if (!is_frag) {
        grace_sb_push_mem(sb, "</", 2);
        grace_sb_push_str(sb, n->tag);
        grace_sb_push_byte(sb, '>');
    }
}

char *grace_ui_to_html(GraceUiNode *n) {
    GraceStrBuilder *sb = grace_sb_with_capacity(256);
    grace_ui_write_html(n, sb);
    return grace_html_into_str(sb);
}

int64_t grace_ui_diff_count(GraceUiNode *a, GraceUiNode *b) {
    if (a == b) return 0;
    if (!a || !b) return 1;
    int64_t diffs = 0;
    if (strcmp(a->tag, b->tag) != 0) diffs++;
    if (strcmp(a->id, b->id) != 0) diffs++;
    if (strcmp(a->cls, b->cls) != 0) diffs++;
    if (strcmp(a->text, b->text) != 0) diffs++;
    if (a->prop_len != b->prop_len) {
        diffs += (a->prop_len > b->prop_len) ? (a->prop_len - b->prop_len) : (b->prop_len - a->prop_len);
    }
    int64_t mp = (a->prop_len < b->prop_len) ? a->prop_len : b->prop_len;
    for (int64_t i = 0; i < mp; i++) {
        if (strcmp(a->props[i].key, b->props[i].key) != 0 || strcmp(a->props[i].val, b->props[i].val) != 0) {
            diffs++;
        }
    }
    int64_t mc = (a->child_len < b->child_len) ? a->child_len : b->child_len;
    for (int64_t i = 0; i < mc; i++) {
        diffs += grace_ui_diff_count(a->children[i], b->children[i]);
    }
    if (a->child_len != b->child_len) {
        diffs += (a->child_len > b->child_len) ? (a->child_len - b->child_len) : (b->child_len - a->child_len);
    }
    return diffs;
}

void grace_html_open(GraceHtml *h, const char *tag, const char *cls) {
    if (!h || !tag) return;
    grace_sb_push_byte(h, '<');
    grace_sb_push_str(h, tag);
    if (cls && cls[0]) {
        grace_sb_push_mem(h, " class=\"", 8);
        grace_sb_push_escaped_html(h, cls, strlen(cls));
        grace_sb_push_byte(h, '"');
    }
    grace_sb_push_byte(h, '>');
}

void grace_html_open_id(GraceHtml *h, const char *tag, const char *id, const char *cls) {
    if (!h || !tag) return;
    grace_sb_push_byte(h, '<');
    grace_sb_push_str(h, tag);
    if (id && id[0]) {
        grace_sb_push_mem(h, " id=\"", 5);
        grace_sb_push_escaped_html(h, id, strlen(id));
        grace_sb_push_byte(h, '"');
    }
    if (cls && cls[0]) {
        grace_sb_push_mem(h, " class=\"", 8);
        grace_sb_push_escaped_html(h, cls, strlen(cls));
        grace_sb_push_byte(h, '"');
    }
    grace_sb_push_byte(h, '>');
}

void grace_html_open_attrs(GraceHtml *h, const char *tag, const char *attrs) {
    if (!h || !tag) return;
    grace_sb_push_byte(h, '<');
    grace_sb_push_str(h, tag);
    if (attrs && attrs[0]) {
        grace_sb_push_byte(h, ' ');
        grace_sb_push_str(h, attrs);
    }
    grace_sb_push_byte(h, '>');
}

void grace_html_close(GraceHtml *h, const char *tag) {
    if (!h || !tag) return;
    grace_sb_push_mem(h, "</", 2);
    grace_sb_push_str(h, tag);
    grace_sb_push_byte(h, '>');
}

void grace_html_elem(GraceHtml *h, const char *tag, const char *cls, const char *text) {
    grace_html_open(h, tag, cls);
    if (text) grace_sb_push_escaped_html(h, text, strlen(text));
    grace_html_close(h, tag);
}

void grace_html_link(GraceHtml *h, const char *cls, const char *href, const char *text) {
    if (!h) return;
    grace_sb_push_mem(h, "<a", 2);
    if (cls && cls[0]) {
        grace_sb_push_mem(h, " class=\"", 8);
        grace_sb_push_escaped_html(h, cls, strlen(cls));
        grace_sb_push_byte(h, '"');
    }
    grace_sb_push_mem(h, " href=\"", 7);
    if (href) grace_sb_push_escaped_html(h, href, strlen(href));
    grace_sb_push_mem(h, "\">", 2);
    if (text) grace_sb_push_escaped_html(h, text, strlen(text));
    grace_sb_push_mem(h, "</a>", 4);
}

/* ---------- Grace Lexical Syntax Highlighter ---------- */

static int grace_is_ident_start(uint8_t c) {
    return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

static int grace_is_ident_cont(uint8_t c) {
    return grace_is_ident_start(c) || (c >= '0' && c <= '9');
}

static int grace_is_keyword(const char *s, size_t n) {
    static const char *const KWS[] = {
        "fn","pub","priv","let","var","mut","take","move","struct","enum","trait","impl",
        "effect","with","throws","throw","return","if","else","match","while","for","in",
        "loop","break","continue","become","assert","check","requires","ensures","true",
        "false","use","const","type","comptime","test","sync","abort","ctl","where","as","self","Self","html","ui","island"
    };
    for (size_t i = 0; i < sizeof(KWS) / sizeof(KWS[0]); i++) {
        if (strlen(KWS[i]) == n && memcmp(s, KWS[i], n) == 0) return 1;
    }
    return 0;
}

static int grace_is_builtin_type(const char *s, size_t n) {
    static const char *const TYS[] = {
        "i8","i16","i32","i64","u8","u16","u32","u64","f32","f64","bool","str","char","never",
        "Vec","Bytes","Arena","HashMap","SecureMap","HashSet","StrMap","BitSet","Deque",
        "BinaryHeap","StringBuilder","Html","UiNode","JsonDoc","Rng","AtomicI64","Duration","Option","Result","HttpServer"
    };
    for (size_t i = 0; i < sizeof(TYS) / sizeof(TYS[0]); i++) {
        if (strlen(TYS[i]) == n && memcmp(s, TYS[i], n) == 0) return 1;
    }
    return 0;
}

static void grace_highlight_into(GraceStrBuilder *sb, const char *code, size_t len) {
    size_t i = 0;
    while (i < len) {
        char c = code[i];
        /* Line comment */
        if (c == '/' && i + 1 < len && code[i + 1] == '/') {
            size_t st = i;
            while (i < len && code[i] != '\n') i++;
            grace_sb_push_mem(sb, "<span class=\"tok-cm\">", 21);
            grace_sb_push_escaped_html(sb, code + st, i - st);
            grace_sb_push_mem(sb, "</span>", 7);
            continue;
        }
        /* Nestable block comment */
        if (c == '/' && i + 1 < len && code[i + 1] == '*') {
            size_t st = i;
            int depth = 1;
            i += 2;
            while (i < len && depth > 0) {
                if (code[i] == '/' && i + 1 < len && code[i + 1] == '*') { depth++; i += 2; }
                else if (code[i] == '*' && i + 1 < len && code[i + 1] == '/') { depth--; i += 2; }
                else i++;
            }
            grace_sb_push_mem(sb, "<span class=\"tok-cm\">", 21);
            grace_sb_push_escaped_html(sb, code + st, i - st);
            grace_sb_push_mem(sb, "</span>", 7);
            continue;
        }
        /* String literal */
        if (c == '"') {
            size_t st = i++;
            while (i < len && code[i] != '"') {
                if (code[i] == '\\' && i + 1 < len) i += 2;
                else i++;
            }
            if (i < len) i++;
            grace_sb_push_mem(sb, "<span class=\"tok-str\">", 22);
            grace_sb_push_escaped_html(sb, code + st, i - st);
            grace_sb_push_mem(sb, "</span>", 7);
            continue;
        }
        /* Attribute `@...` */
        if (c == '@' && i + 1 < len && grace_is_ident_start((uint8_t)code[i + 1])) {
            size_t st = i++;
            while (i < len && grace_is_ident_cont((uint8_t)code[i])) i++;
            grace_sb_push_mem(sb, "<span class=\"tok-at\">", 21);
            grace_sb_push_escaped_html(sb, code + st, i - st);
            grace_sb_push_mem(sb, "</span>", 7);
            continue;
        }
        /* Number */
        if (c >= '0' && c <= '9') {
            size_t st = i++;
            while (i < len && (grace_is_ident_cont((uint8_t)code[i]) || (code[i] == '.' && i + 1 < len && code[i + 1] >= '0' && code[i + 1] <= '9'))) {
                i++;
            }
            grace_sb_push_mem(sb, "<span class=\"tok-num\">", 22);
            grace_sb_push_escaped_html(sb, code + st, i - st);
            grace_sb_push_mem(sb, "</span>", 7);
            continue;
        }
        /* Identifier / keyword / type / function call */
        if (grace_is_ident_start((uint8_t)c)) {
            size_t st = i++;
            while (i < len && grace_is_ident_cont((uint8_t)code[i])) i++;
            size_t n = i - st;
            const char *cls = NULL;
            if (grace_is_keyword(code + st, n)) cls = "tok-kw";
            else if (grace_is_builtin_type(code + st, n) || (code[st] >= 'A' && code[st] <= 'Z')) cls = "tok-ty";
            else if (i < len && code[i] == '(') cls = "tok-fn";
            if (cls) {
                grace_sb_push_mem(sb, "<span class=\"", 13);
                grace_sb_push_str(sb, cls);
                grace_sb_push_mem(sb, "\">", 2);
                grace_sb_push_escaped_html(sb, code + st, n);
                grace_sb_push_mem(sb, "</span>", 7);
            } else {
                grace_sb_push_escaped_html(sb, code + st, n);
            }
            continue;
        }
        /* Single character */
        grace_sb_push_escaped_html(sb, code + i, 1);
        i++;
    }
}

void grace_html_code_grace(GraceHtml *h, const char *code) {
    if (!h) return;
    grace_sb_push_mem(h, "<pre class=\"gr-code\"><code>", 27);
    if (code) grace_highlight_into(h, code, strlen(code));
    grace_sb_push_mem(h, "</code></pre>", 13);
}

void grace_html_island(GraceHtml *h, const char *name, const char *wasm_url, const char *trigger, const char *props, const char *ssr_html) {
    if (!h) return;
    grace_sb_push_mem(h, "<grace-island data-island=\"", 27);
    if (name) grace_sb_push_escaped_html(h, name, strlen(name));
    grace_sb_push_mem(h, "\" data-wasm=\"", 13);
    if (wasm_url) grace_sb_push_escaped_html(h, wasm_url, strlen(wasm_url));
    grace_sb_push_mem(h, "\" data-trigger=\"", 16);
    if (trigger && trigger[0]) grace_sb_push_escaped_html(h, trigger, strlen(trigger));
    else grace_sb_push_mem(h, "visible", 7);
    if (props && props[0]) {
        grace_sb_push_mem(h, "\" data-props=\"", 14);
        grace_sb_push_escaped_html(h, props, strlen(props));
    }
    grace_sb_push_mem(h, "\">", 2);
    if (ssr_html) grace_sb_push_str(h, ssr_html);
    grace_sb_push_mem(h, "</grace-island>", 15);
}

/* ---------- Standalone `std.web` Helpers ---------- */

char *grace_web_escape_html(const char *s) {
    GraceStrBuilder *sb = grace_sb_with_capacity(s ? (int64_t)strlen(s) + 16 : 16);
    if (s) grace_sb_push_escaped_html(sb, s, strlen(s));
    char *out = grace_sb_finish(sb);
    grace_sb_free(sb);
    return out;
}

char *grace_web_escape_attr(const char *s) { return grace_web_escape_html(s); }

char *grace_web_slugify(const char *s) {
    if (!s) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    size_t len = strlen(s);
    char *out = (char *)malloc(len + 1);
    size_t o = 0;
    int prev_dash = 1;
    for (size_t i = 0; i < len; i++) {
        uint8_t c = (uint8_t)s[i];
        if (c >= 'A' && c <= 'Z') { out[o++] = (char)(c + 32); prev_dash = 0; }
        else if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) { out[o++] = (char)c; prev_dash = 0; }
        else if (!prev_dash) { out[o++] = '-'; prev_dash = 1; }
    }
    while (o > 0 && out[o - 1] == '-') o--;
    out[o] = '\0';
    return out;
}

char *grace_web_minify_css(const char *css) {
    if (!css) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    size_t len = strlen(css);
    char *out = (char *)malloc(len + 1);
    size_t i = 0, o = 0;
    char quote = 0;
    int pending_sp = 0;
    while (i < len) {
        char c = css[i];
        if (quote) {
            out[o++] = c;
            if (c == '\\' && i + 1 < len) { out[o++] = css[++i]; }
            else if (c == quote) quote = 0;
            i++;
            continue;
        }
        if (c == '/' && i + 1 < len && css[i + 1] == '*') {
            i += 2;
            while (i + 1 < len && !(css[i] == '*' && css[i + 1] == '/')) i++;
            if (i + 1 < len) i += 2;
            continue;
        }
        if (c == '"' || c == '\'') {
            if (pending_sp && o > 0 && out[o - 1] != '{' && out[o - 1] != ':' && out[o - 1] != ';' && out[o - 1] != ',' && out[o - 1] != '(') {
                out[o++] = ' ';
            }
            pending_sp = 0;
            quote = c;
            out[o++] = c;
            i++;
            continue;
        }
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
            pending_sp = 1;
            i++;
            continue;
        }
        if (c == '{' || c == '}' || c == ';' || c == ',' || c == '>' || c == '~') {
            pending_sp = 0;
            out[o++] = c;
            i++;
            continue;
        }
        if (pending_sp && o > 0) {
            char prev = out[o - 1];
            if (prev != '{' && prev != '}' && prev != ';' && prev != ',' && prev != ':' && prev != '(' && prev != '>' && prev != '~') {
                out[o++] = ' ';
            }
        }
        pending_sp = 0;
        out[o++] = c;
        i++;
    }
    out[o] = '\0';
    return out;
}

char *grace_web_highlight_grace(const char *code) {
    GraceStrBuilder *sb = grace_sb_with_capacity(code ? (int64_t)strlen(code) * 2 + 64 : 16);
    if (code) grace_highlight_into(sb, code, strlen(code));
    char *out = grace_sb_finish(sb);
    grace_sb_free(sb);
    return out;
}

/* ---------- CommonMark/GFM Markdown -> Semantic HTML ---------- */

static void md_render_inline(GraceStrBuilder *sb, const char *s, size_t len) {
    size_t i = 0;
    while (i < len) {
        /* Inline code `...` */
        if (s[i] == '`') {
            size_t j = i + 1;
            while (j < len && s[j] != '`') j++;
            if (j < len) {
                grace_sb_push_mem(sb, "<code>", 6);
                grace_sb_push_escaped_html(sb, s + i + 1, j - (i + 1));
                grace_sb_push_mem(sb, "</code>", 7);
                i = j + 1;
                continue;
            }
        }
        /* Bold **...** */
        if (i + 3 < len && s[i] == '*' && s[i + 1] == '*') {
            size_t j = i + 2;
            while (j + 1 < len && !(s[j] == '*' && s[j + 1] == '*')) j++;
            if (j + 1 < len) {
                grace_sb_push_mem(sb, "<strong>", 8);
                md_render_inline(sb, s + i + 2, j - (i + 2));
                grace_sb_push_mem(sb, "</strong>", 9);
                i = j + 2;
                continue;
            }
        }
        /* Italic *...* */
        if (s[i] == '*' && i + 2 < len && s[i + 1] != ' ' && s[i + 1] != '*') {
            size_t j = i + 1;
            while (j < len && s[j] != '*') j++;
            if (j < len) {
                grace_sb_push_mem(sb, "<em>", 4);
                md_render_inline(sb, s + i + 1, j - (i + 1));
                grace_sb_push_mem(sb, "</em>", 5);
                i = j + 1;
                continue;
            }
        }
        /* Link [text](url) */
        if (s[i] == '[') {
            size_t close_b = i + 1;
            while (close_b < len && s[close_b] != ']') close_b++;
            if (close_b + 2 < len && s[close_b + 1] == '(') {
                size_t close_p = close_b + 2;
                while (close_p < len && s[close_p] != ')') close_p++;
                if (close_p < len) {
                    grace_sb_push_mem(sb, "<a href=\"", 9);
                    grace_sb_push_escaped_html(sb, s + close_b + 2, close_p - (close_b + 2));
                    grace_sb_push_mem(sb, "\">", 2);
                    md_render_inline(sb, s + i + 1, close_b - (i + 1));
                    grace_sb_push_mem(sb, "</a>", 4);
                    i = close_p + 1;
                    continue;
                }
            }
        }
        grace_sb_push_escaped_html(sb, s + i, 1);
        i++;
    }
}

static int md_is_table_sep(const char *line, size_t len) {
    if (len < 3 || line[0] != '|') return 0;
    int dashes = 0;
    for (size_t i = 0; i < len; i++) {
        char c = line[i];
        if (c == '-') dashes++;
        else if (c != '|' && c != ':' && c != ' ' && c != '\t') return 0;
    }
    return dashes >= 2;
}

static void md_emit_table_row(GraceStrBuilder *sb, const char *line, size_t len, const char *cell_tag) {
    grace_sb_push_mem(sb, "<tr>", 4);
    size_t i = 0;
    if (i < len && line[i] == '|') i++;
    size_t end = len;
    while (end > i && (line[end - 1] == ' ' || line[end - 1] == '\t')) end--;
    if (end > i && line[end - 1] == '|') end--;
    while (i <= end) {
        size_t j = i;
        while (j < end && line[j] != '|') j++;
        size_t a = i, b = j;
        while (a < b && (line[a] == ' ' || line[a] == '\t')) a++;
        while (b > a && (line[b - 1] == ' ' || line[b - 1] == '\t')) b--;
        grace_sb_push_byte(sb, '<');
        grace_sb_push_str(sb, cell_tag);
        grace_sb_push_byte(sb, '>');
        md_render_inline(sb, line + a, b - a);
        grace_sb_push_mem(sb, "</", 2);
        grace_sb_push_str(sb, cell_tag);
        grace_sb_push_byte(sb, '>');
        if (j >= end) break;
        i = j + 1;
    }
    grace_sb_push_mem(sb, "</tr>\n", 6);
}

char *grace_web_markdown_to_html(const char *md) {
    if (!md) { char *z = (char *)malloc(1); z[0] = '\0'; return z; }
    size_t len = strlen(md);
    GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)len * 2 + 256);
    size_t pos = 0;
    int in_ul = 0, in_ol = 0, in_bq = 0;

    while (pos < len) {
        size_t lstart = pos;
        while (pos < len && md[pos] != '\n') pos++;
        size_t lend = pos;
        if (lend > lstart && md[lend - 1] == '\r') lend--;
        if (pos < len && md[pos] == '\n') pos++;
        const char *line = md + lstart;
        size_t llen = lend - lstart;

        /* Skip leading whitespace for blank check */
        size_t lead = 0;
        while (lead < llen && (line[lead] == ' ' || line[lead] == '\t')) lead++;
        if (lead == llen) {
            if (in_ul) { grace_sb_push_mem(sb, "</ul>\n", 6); in_ul = 0; }
            if (in_ol) { grace_sb_push_mem(sb, "</ol>\n", 6); in_ol = 0; }
            if (in_bq) { grace_sb_push_mem(sb, "</blockquote>\n", 14); in_bq = 0; }
            continue;
        }

        /* Fenced code block ```lang */
        if (llen - lead >= 3 && memcmp(line + lead, "```", 3) == 0) {
            if (in_ul) { grace_sb_push_mem(sb, "</ul>\n", 6); in_ul = 0; }
            if (in_ol) { grace_sb_push_mem(sb, "</ol>\n", 6); in_ol = 0; }
            if (in_bq) { grace_sb_push_mem(sb, "</blockquote>\n", 14); in_bq = 0; }
            const char *lang = line + lead + 3;
            size_t lang_len = llen - lead - 3;
            while (lang_len > 0 && (lang[lang_len - 1] == ' ' || lang[lang_len - 1] == '\t')) lang_len--;
            int is_grace = (lang_len == 5 && memcmp(lang, "grace", 5) == 0);
            size_t cstart = pos;
            size_t cend = pos;
            while (pos < len) {
                size_t nl = pos;
                while (pos < len && md[pos] != '\n') pos++;
                size_t ne = pos;
                if (ne > nl && md[ne - 1] == '\r') ne--;
                if (pos < len && md[pos] == '\n') pos++;
                size_t cl = 0;
                while (cl < ne - nl && (md[nl + cl] == ' ' || md[nl + cl] == '\t')) cl++;
                if (ne - nl - cl >= 3 && memcmp(md + nl + cl, "```", 3) == 0) {
                    cend = nl;
                    break;
                }
                cend = pos;
            }
            if (cend > cstart && md[cend - 1] == '\n') cend--;
            grace_sb_push_mem(sb, "<pre class=\"gr-code\"><code>", 27);
            if (is_grace) grace_highlight_into(sb, md + cstart, cend - cstart);
            else grace_sb_push_escaped_html(sb, md + cstart, cend - cstart);
            grace_sb_push_mem(sb, "</code></pre>\n", 14);
            continue;
        }

        /* Headings #..#### */
        if (line[lead] == '#') {
            if (in_ul) { grace_sb_push_mem(sb, "</ul>\n", 6); in_ul = 0; }
            if (in_ol) { grace_sb_push_mem(sb, "</ol>\n", 6); in_ol = 0; }
            if (in_bq) { grace_sb_push_mem(sb, "</blockquote>\n", 14); in_bq = 0; }
            size_t h = 0;
            while (lead + h < llen && line[lead + h] == '#' && h < 4) h++;
            if (lead + h < llen && line[lead + h] == ' ') {
                const char *htxt = line + lead + h + 1;
                size_t hlen = llen - (lead + h + 1);
                char *hdup = (char *)malloc(hlen + 1);
                memcpy(hdup, htxt, hlen); hdup[hlen] = '\0';
                char *slug = grace_web_slugify(hdup);
                free(hdup);
                char tag[4] = {'h', (char)('0' + h), '\0', '\0'};
                grace_sb_push_byte(sb, '<');
                grace_sb_push_str(sb, tag);
                grace_sb_push_mem(sb, " id=\"", 5);
                grace_sb_push_str(sb, slug);
                grace_sb_push_mem(sb, "\">", 2);
                free(slug);
                md_render_inline(sb, htxt, hlen);
                grace_sb_push_mem(sb, "</", 2);
                grace_sb_push_str(sb, tag);
                grace_sb_push_mem(sb, ">\n", 2);
                continue;
            }
        }

        /* Horizontal rule --- */
        if (llen - lead >= 3 && memcmp(line + lead, "---", 3) == 0) {
            if (in_ul) { grace_sb_push_mem(sb, "</ul>\n", 6); in_ul = 0; }
            if (in_ol) { grace_sb_push_mem(sb, "</ol>\n", 6); in_ol = 0; }
            if (in_bq) { grace_sb_push_mem(sb, "</blockquote>\n", 14); in_bq = 0; }
            grace_sb_push_mem(sb, "<hr>\n", 5);
            continue;
        }

        /* Blockquote > ... */
        if (line[lead] == '>' && (lead + 1 == llen || line[lead + 1] == ' ')) {
            if (in_ul) { grace_sb_push_mem(sb, "</ul>\n", 6); in_ul = 0; }
            if (in_ol) { grace_sb_push_mem(sb, "</ol>\n", 6); in_ol = 0; }
            if (!in_bq) { grace_sb_push_mem(sb, "<blockquote><p>", 15); in_bq = 1; }
            else grace_sb_push_byte(sb, ' ');
            size_t off = lead + 1 + (lead + 1 < llen && line[lead + 1] == ' ' ? 1 : 0);
            md_render_inline(sb, line + off, llen - off);
            continue;
        } else if (in_bq) {
            grace_sb_push_mem(sb, "</p></blockquote>\n", 18);
            in_bq = 0;
        }

        /* GFM Pipe Table */
        if (line[lead] == '|') {
            /* Peek next line for |---| separator */
            size_t p2 = pos;
            while (p2 < len && md[p2] != '\n') p2++;
            size_t p2e = (p2 > pos && md[p2 - 1] == '\r') ? p2 - 1 : p2;
            if (pos < len && md_is_table_sep(md + pos, p2e - pos)) {
                if (in_ul) { grace_sb_push_mem(sb, "</ul>\n", 6); in_ul = 0; }
                if (in_ol) { grace_sb_push_mem(sb, "</ol>\n", 6); in_ol = 0; }
                grace_sb_push_mem(sb, "<div class=\"gr-table-wrap\"><table><thead>\n", 42);
                md_emit_table_row(sb, line + lead, llen - lead, "th");
                grace_sb_push_mem(sb, "</thead><tbody>\n", 16);
                pos = (p2 < len && md[p2] == '\n') ? p2 + 1 : p2;
                while (pos < len) {
                    size_t rs = pos;
                    while (pos < len && md[pos] != '\n') pos++;
                    size_t re = (pos > rs && md[pos - 1] == '\r') ? pos - 1 : pos;
                    if (re <= rs || md[rs] != '|') { pos = rs; break; }
                    if (pos < len && md[pos] == '\n') pos++;
                    md_emit_table_row(sb, md + rs, re - rs, "td");
                }
                grace_sb_push_mem(sb, "</tbody></table></div>\n", 23);
                continue;
            }
        }

        /* Unordered list - / * */
        if ((line[lead] == '-' || line[lead] == '*') && lead + 1 < llen && line[lead + 1] == ' ') {
            if (in_ol) { grace_sb_push_mem(sb, "</ol>\n", 6); in_ol = 0; }
            if (!in_ul) { grace_sb_push_mem(sb, "<ul>\n", 5); in_ul = 1; }
            grace_sb_push_mem(sb, "<li>", 4);
            md_render_inline(sb, line + lead + 2, llen - (lead + 2));
            grace_sb_push_mem(sb, "</li>\n", 6);
            continue;
        }

        /* Ordered list 1. ... */
        size_t d = lead;
        while (d < llen && line[d] >= '0' && line[d] <= '9') d++;
        if (d > lead && d + 1 < llen && line[d] == '.' && line[d + 1] == ' ') {
            if (in_ul) { grace_sb_push_mem(sb, "</ul>\n", 6); in_ul = 0; }
            if (!in_ol) {
                int64_t start_num = 0;
                for (size_t k = lead; k < d; k++) start_num = start_num * 10 + (line[k] - '0');
                if (start_num > 1) {
                    grace_sb_push_mem(sb, "<ol start=\"", 11);
                    grace_sb_push_i64(sb, start_num);
                    grace_sb_push_mem(sb, "\">\n", 3);
                } else {
                    grace_sb_push_mem(sb, "<ol>\n", 5);
                }
                in_ol = 1;
            }
            grace_sb_push_mem(sb, "<li>", 4);
            md_render_inline(sb, line + d + 2, llen - (d + 2));
            grace_sb_push_mem(sb, "</li>\n", 6);
            continue;
        }

        if (in_ul) { grace_sb_push_mem(sb, "</ul>\n", 6); in_ul = 0; }
        if (in_ol) { grace_sb_push_mem(sb, "</ol>\n", 6); in_ol = 0; }
        grace_sb_push_mem(sb, "<p>", 3);
        md_render_inline(sb, line + lead, llen - lead);
        grace_sb_push_mem(sb, "</p>\n", 5);
    }

    if (in_ul) grace_sb_push_mem(sb, "</ul>\n", 6);
    if (in_ol) grace_sb_push_mem(sb, "</ol>\n", 6);
    if (in_bq) grace_sb_push_mem(sb, "</p></blockquote>\n", 18);
    char *out = grace_sb_finish(sb);
    grace_sb_free(sb);
    return out;
}

/* ---------- Full HTML5 Document & <grace-island> 2.8 KiB Runtime ---------- */

char *grace_web_document(const char *title, const char *desc, const char *css, const char *body, const char *scripts) {
    GraceStrBuilder *sb = grace_sb_with_capacity(
        (css ? (int64_t)strlen(css) : 0) + (body ? (int64_t)strlen(body) : 0) + 1024);
    grace_sb_push_str(sb, "<!DOCTYPE html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n"
                          "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">\n"
                          "<meta name=\"theme-color\" content=\"#f6f3ec\">\n<title>");
    if (title) grace_sb_push_escaped_html(sb, title, strlen(title));
    grace_sb_push_str(sb, "</title>\n");
    if (desc && desc[0]) {
        grace_sb_push_str(sb, "<meta name=\"description\" content=\"");
        grace_sb_push_escaped_html(sb, desc, strlen(desc));
        grace_sb_push_str(sb, "\">\n<meta property=\"og:title\" content=\"");
        if (title) grace_sb_push_escaped_html(sb, title, strlen(title));
        grace_sb_push_str(sb, "\">\n<meta property=\"og:description\" content=\"");
        grace_sb_push_escaped_html(sb, desc, strlen(desc));
        grace_sb_push_str(sb, "\">\n<meta property=\"og:type\" content=\"website\">\n"
                              "<meta name=\"twitter:card\" content=\"summary_large_image\">\n");
    }
    if (css && css[0]) {
        char *min = grace_web_minify_css(css);
        grace_sb_push_str(sb, "<style>");
        grace_sb_push_str(sb, min);
        grace_sb_push_str(sb, "</style>\n");
        free(min);
    }
    grace_sb_push_str(sb, "</head>\n<body>\n");
    if (body) grace_sb_push_str(sb, body);
    if (scripts && scripts[0]) {
        grace_sb_push_byte(sb, '\n');
        grace_sb_push_str(sb, scripts);
    }
    grace_sb_push_str(sb, "\n</body>\n</html>\n");
    char *out = grace_sb_finish(sb);
    grace_sb_free(sb);
    return out;
}

char *grace_web_island_tag(const char *name, const char *wasm_url, const char *trigger, const char *props, const char *ssr_html) {
    GraceHtml *h = grace_html_with_capacity(ssr_html ? (int64_t)strlen(ssr_html) + 128 : 128);
    grace_html_island(h, name, wasm_url, trigger, props, ssr_html);
    char *out = grace_html_finish(h);
    grace_html_free(h);
    return out;
}

static const char GRACE_ISLANDS_JS[] =
"// Grace Islands Runtime v0.1 (~3 KiB, zero dependencies)\n"
"const td=new TextDecoder(),modCache=new Map();\n"
"async function loadMod(u){if(!modCache.has(u))modCache.set(u,fetch(u).then(r=>r.arrayBuffer()).then(b=>WebAssembly.compile(b)));return modCache.get(u);}\n"
"async function mountIsland(root){\n"
"  if(root.dataset.hydrated)return;\n"
"  const url=root.dataset.wasm;if(!url)return;\n"
"  let mem,ctx=null,cv=root.querySelector('canvas');\n"
"  const s=(p,l)=>td.decode(new Uint8Array(mem.buffer,p,l));\n"
"  const q=(p,l)=>{const sel=s(p,l);return sel?root.querySelector(sel):root;};\n"
"  const ensureCtx=(w,h)=>{\n"
"    if(!cv)cv=root.querySelector('canvas');if(!cv)return null;\n"
"    const dpr=Math.min(window.devicePixelRatio||1,2);\n"
"    const tw=Math.round(Number(w)*dpr),th=Math.round(Number(h)*dpr);\n"
"    if(cv.width!==tw||cv.height!==th){cv.width=tw;cv.height=th;}\n"
"    if(!ctx)ctx=cv.getContext('2d');\n"
"    ctx.setTransform(dpr,0,0,dpr,0,0);\n"
"    return ctx;\n"
"  };\n"
"  const env={\n"
"    dom_set_text:(sp,sl,tp,tl)=>{const e=q(sp,sl);if(e)e.textContent=s(tp,tl);},\n"
"    dom_set_html:(sp,sl,hp,hl)=>{const e=q(sp,sl);if(e)e.innerHTML=s(hp,hl);},\n"
"    dom_set_i64:(sp,sl,v)=>{const e=q(sp,sl);if(e)e.textContent=v.toString();},\n"
"    dom_set_fixed1:(sp,sl,v,up,ul)=>{const e=q(sp,sl);if(e){const n=Number(v);e.textContent=(n/10).toFixed(1)+s(up,ul);}},\n"
"    dom_set_attr:(sp,sl,ap,al,vp,vl)=>{const e=q(sp,sl);if(e)e.setAttribute(s(ap,al),s(vp,vl));},\n"
"    dom_set_style:(sp,sl,pp,pl,vp,vl)=>{const e=q(sp,sl);if(e)e.style.setProperty(s(pp,pl),s(vp,vl));},\n"
"    dom_set_width_pct:(sp,sl,px10)=>{const e=q(sp,sl);if(e)e.style.width=(Number(px10)/10).toFixed(1)+'%';},\n"
"    dom_set_class:(sp,sl,cp,cl,on)=>{const e=q(sp,sl);if(e)e.classList.toggle(s(cp,cl),on!==0n);},\n"
"    canvas_clear:(w,h,cp,cl)=>{const c=ensureCtx(w,h);if(!c)return;c.fillStyle=s(cp,cl);c.fillRect(0,0,Number(w),Number(h));},\n"
"    canvas_rect:(x,y,w,h,cp,cl)=>{if(!ctx)return;ctx.fillStyle=s(cp,cl);ctx.fillRect(Number(x),Number(y),Number(w),Number(h));},\n"
"    canvas_round_rect:(x,y,w,h,r,cp,cl)=>{if(!ctx)return;ctx.fillStyle=s(cp,cl);ctx.beginPath();ctx.roundRect(Number(x),Number(y),Number(w),Number(h),Number(r));ctx.fill();},\n"
"    canvas_stroke_rect:(x,y,w,h,lw,cp,cl)=>{if(!ctx)return;ctx.strokeStyle=s(cp,cl);ctx.lineWidth=Number(lw);ctx.strokeRect(Number(x)+0.5,Number(y)+0.5,Number(w)-1,Number(h)-1);},\n"
"    canvas_circle:(x,y,r,cp,cl)=>{if(!ctx)return;ctx.fillStyle=s(cp,cl);ctx.beginPath();ctx.arc(Number(x),Number(y),Number(r),0,Math.PI*2);ctx.fill();},\n"
"    canvas_glow:(x,y,r,ap,cp,cl)=>{if(!ctx)return;const nx=Number(x),ny=Number(y),nr=Math.max(1,Number(r));const g=ctx.createRadialGradient(nx,ny,0,nx,ny,nr);ctx.save();ctx.globalAlpha=Math.max(0,Math.min(1,Number(ap)/100));g.addColorStop(0,s(cp,cl));g.addColorStop(0.45,s(cp,cl)+'55');g.addColorStop(1,'rgba(0,0,0,0)');ctx.fillStyle=g;ctx.fillRect(nx-nr,ny-nr,nr*2,nr*2);ctx.restore();},\n"
"    canvas_alpha_rect:(x,y,w,h,ap,cp,cl)=>{if(!ctx)return;ctx.save();ctx.globalAlpha=Math.max(0,Math.min(1,Number(ap)/100));ctx.fillStyle=s(cp,cl);ctx.fillRect(Number(x),Number(y),Number(w),Number(h));ctx.restore();},\n"
"    canvas_line:(x1,y1,x2,y2,lw,cp,cl)=>{if(!ctx)return;ctx.strokeStyle=s(cp,cl);ctx.lineWidth=Number(lw);ctx.beginPath();ctx.moveTo(Number(x1),Number(y1));ctx.lineTo(Number(x2),Number(y2));ctx.stroke();},\n"
"    canvas_text:(x,y,sz,cp,cl,tp,tl)=>{if(!ctx)return;ctx.fillStyle=s(cp,cl);ctx.font='600 '+Number(sz)+'px \"JetBrains Mono\",ui-monospace,monospace';ctx.textAlign='left';ctx.fillText(s(tp,tl),Number(x),Number(y));},\n"
"    canvas_text_right:(x,y,sz,cp,cl,tp,tl)=>{if(!ctx)return;ctx.fillStyle=s(cp,cl);ctx.font='700 '+Number(sz)+'px \"JetBrains Mono\",ui-monospace,monospace';ctx.textAlign='right';ctx.fillText(s(tp,tl),Number(x),Number(y));},\n"
"    canvas_text_i64:(x,y,sz,cp,cl,v)=>{if(!ctx)return;ctx.fillStyle=s(cp,cl);ctx.font='700 '+Number(sz)+'px \"JetBrains Mono\",ui-monospace,monospace';ctx.textAlign='left';ctx.fillText(v.toString(),Number(x),Number(y));},\n"
"    log_i64:(v)=>console.log('[grace]',v.toString()),\n"
"    now_ms:()=>BigInt(Math.round(performance.now())),\n"
"  };\n"
"  const mod=await loadMod(url);\n"
"  const inst=await WebAssembly.instantiate(mod,{env});\n"
"  const ex=inst.exports;mem=ex.memory;\n"
"  if(typeof ex.mount==='function')ex.mount();\n"
"  if(typeof ex.on_uv==='function'){\n"
"    const syncUv=()=>ex.on_uv(document.documentElement.dataset.uv==='1'?1n:0n);\n"
"    window.addEventListener('grace:uv',syncUv);syncUv();\n"
"  }\n"
"  if(cv&&(typeof ex.on_pointer==='function'||typeof ex.on_down==='function')){\n"
"    const mapPt=ev=>{const r=cv.getBoundingClientRect(),bw=Number(cv.getAttribute('width')||r.width),bh=Number(cv.getAttribute('height')||r.height);return[BigInt(Math.round((ev.clientX-r.left)*bw/Math.max(1,r.width))),BigInt(Math.round((ev.clientY-r.top)*bh/Math.max(1,r.height)))];};\n"
"    if(typeof ex.on_pointer==='function')root.addEventListener('pointermove',ev=>{const[x,y]=mapPt(ev);ex.on_pointer(x,y);});\n"
"    if(typeof ex.on_down==='function')root.addEventListener('pointerdown',ev=>{const[x,y]=mapPt(ev);ex.on_down(x,y);});\n"
"  }\n"
"  root.addEventListener('click',ev=>{\n"
"    const t=ev.target.closest('[data-on-click]');if(!t||!root.contains(t))return;\n"
"    const fn=ex[t.dataset.onClick];if(typeof fn==='function')fn(BigInt(t.dataset.arg||0));\n"
"  });\n"
"  const onVal=ev=>{\n"
"    const t=ev.target.closest('[data-on-input],[data-on-change]');if(!t||!root.contains(t))return;\n"
"    const name=ev.type==='input'?t.dataset.onInput:(t.dataset.onChange||t.dataset.onInput);\n"
"    if(!name)return;const fn=ex[name];if(typeof fn==='function')fn(BigInt(Math.round(Number(t.value||0))));\n"
"  };\n"
"  root.addEventListener('input',onVal);root.addEventListener('change',onVal);\n"
"  if(typeof ex.on_frame==='function'){\n"
"    let vis=true,t0=performance.now();\n"
"    const io=new IntersectionObserver(es=>{vis=es[0].isIntersecting;});io.observe(root);\n"
"    const tick=now=>{if(vis&&!document.hidden)ex.on_frame(BigInt(Math.round(now-t0)));requestAnimationFrame(tick);};\n"
"    requestAnimationFrame(tick);\n"
"  }\n"
"  root.dataset.hydrated='1';\n"
"}\n"
"const io=new IntersectionObserver(es=>{for(const e of es)if(e.isIntersecting){io.unobserve(e.target);mountIsland(e.target);}},{rootMargin:'120px'});\n"
"for(const el of document.querySelectorAll('grace-island')){\n"
"  const tr=el.dataset.trigger||'visible';\n"
"  if(tr==='load')mountIsland(el);\n"
"  else if(tr==='idle')(window.requestIdleCallback||setTimeout)(()=>mountIsland(el));\n"
"  else io.observe(el);\n"
"}\n";

char *grace_web_islands_runtime_js(void) {
    size_t n = sizeof(GRACE_ISLANDS_JS) - 1;
    char *out = (char *)malloc(n + 1);
    memcpy(out, GRACE_ISLANDS_JS, n + 1);
    return out;
}

/* ---------- Native Zero-Dependency POSIX HTTP/1.1 Server & Client (`std.http`) ---------- */

static const char *grace_mime_type(const char *path) {
    const char *dot = strrchr(path, '.');
    if (!dot) return "application/octet-stream";
    if (strcmp(dot, ".html") == 0 || strcmp(dot, ".htm") == 0) return "text/html; charset=utf-8";
    if (strcmp(dot, ".css") == 0) return "text/css; charset=utf-8";
    if (strcmp(dot, ".js") == 0 || strcmp(dot, ".mjs") == 0) return "application/javascript; charset=utf-8";
    if (strcmp(dot, ".wasm") == 0) return "application/wasm";
    if (strcmp(dot, ".svg") == 0) return "image/svg+xml";
    if (strcmp(dot, ".png") == 0) return "image/png";
    if (strcmp(dot, ".jpg") == 0 || strcmp(dot, ".jpeg") == 0) return "image/jpeg";
    if (strcmp(dot, ".webp") == 0) return "image/webp";
    if (strcmp(dot, ".json") == 0) return "application/json; charset=utf-8";
    if (strcmp(dot, ".xml") == 0) return "application/xml; charset=utf-8";
    if (strcmp(dot, ".txt") == 0) return "text/plain; charset=utf-8";
    if (strcmp(dot, ".woff2") == 0) return "font/woff2";
    return "application/octet-stream";
}

static const char *grace_http_status_text(int64_t code) {
    switch (code) {
        case 200: return "OK";
        case 201: return "Created";
        case 202: return "Accepted";
        case 204: return "No Content";
        case 301: return "Moved Permanently";
        case 302: return "Found";
        case 304: return "Not Modified";
        case 307: return "Temporary Redirect";
        case 308: return "Permanent Redirect";
        case 400: return "Bad Request";
        case 401: return "Unauthorized";
        case 403: return "Forbidden";
        case 404: return "Not Found";
        case 405: return "Method Not Allowed";
        case 409: return "Conflict";
        case 413: return "Payload Too Large";
        case 422: return "Unprocessable Entity";
        case 429: return "Too Many Requests";
        case 500: return "Internal Server Error";
        case 502: return "Bad Gateway";
        case 503: return "Service Unavailable";
        default: return (code >= 200 && code < 300) ? "OK" : (code >= 400 && code < 500) ? "Client Error" : "Server Error";
    }
}

static int grace_ascii_ieq(const char *a, const char *b) {
    if (!a || !b) return 0;
    while (*a && *b) {
        unsigned char ca = (unsigned char)*a++;
        unsigned char cb = (unsigned char)*b++;
        if (ca >= 'A' && ca <= 'Z') ca += 32;
        if (cb >= 'A' && cb <= 'Z') cb += 32;
        if (ca != cb) return 0;
    }
    return *a == '\0' && *b == '\0';
}

static char *grace_http_dup_n(const char *s, size_t n) {
    char *out = (char *)malloc(n + 1);
    if (!out) grace_trap("oom", "failed to allocate http string");
    if (n > 0 && s) memcpy(out, s, n);
    out[n] = '\0';
    return out;
}

static char *grace_http_dup(const char *s) {
    return s ? grace_http_dup_n(s, strlen(s)) : grace_http_dup_n("", 0);
}

char *grace_url_encode(const char *s) {
    if (!s) return grace_http_dup_n("", 0);
    static const char HEX[] = "0123456789ABCDEF";
    size_t len = strlen(s);
    GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)(len * 3 + 1));
    for (size_t i = 0; i < len; i++) {
        unsigned char c = (unsigned char)s[i];
        if ((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') ||
            c == '-' || c == '_' || c == '.' || c == '~') {
            grace_sb_push_byte(sb, c);
        } else {
            char buf[3] = {'%', HEX[c >> 4], HEX[c & 15]};
            grace_sb_push_mem(sb, buf, 3);
        }
    }
    char *out = grace_sb_finish(sb);
    grace_sb_free(sb);
    return out;
}

static char *grace_url_decode_inner(const char *s, size_t len, int plus_as_space) {
    char *out = (char *)malloc(len + 1);
    if (!out) grace_trap("oom", "failed to allocate url decode");
    size_t o = 0;
    for (size_t i = 0; i < len; i++) {
        if (s[i] == '%' && i + 2 < len) {
            int hi = hex_nibble((uint8_t)s[i + 1]);
            int lo = hex_nibble((uint8_t)s[i + 2]);
            if (hi >= 0 && lo >= 0) {
                out[o++] = (char)((hi << 4) | lo);
                i += 2;
                continue;
            }
        } else if (plus_as_space && s[i] == '+') {
            out[o++] = ' ';
            continue;
        }
        out[o++] = s[i];
    }
    out[o] = '\0';
    return out;
}

char *grace_url_decode(const char *s) {
    if (!s) return grace_http_dup_n("", 0);
    return grace_url_decode_inner(s, strlen(s), 1);
}

typedef struct {
    char *k;
    char *v;
} GraceHttpKV;

static void grace_http_kv_push(GraceHttpKV **arr, size_t *len, size_t *cap, const char *k, const char *v) {
    if (*len >= *cap) {
        size_t nc = (*cap == 0) ? 8 : (*cap * 2);
        *arr = (GraceHttpKV *)realloc(*arr, nc * sizeof(GraceHttpKV));
        *cap = nc;
    }
    (*arr)[*len].k = grace_http_dup(k);
    (*arr)[*len].v = grace_http_dup(v);
    (*len)++;
}

static void grace_http_kv_free(GraceHttpKV *arr, size_t len) {
    for (size_t i = 0; i < len; i++) {
        free(arr[i].k);
        free(arr[i].v);
    }
    free(arr);
}

static inline int grace_ascii_nieq(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        unsigned char ca = (unsigned char)a[i];
        unsigned char cb = (unsigned char)b[i];
        if (ca >= 'A' && ca <= 'Z') ca += 32;
        if (cb >= 'A' && cb <= 'Z') cb += 32;
        if (ca != cb) return 0;
    }
    return 1;
}

static inline size_t grace_http_u64_to_dec(char *dst, uint64_t v) {
    char tmp[24];
    size_t n = 0;
    do {
        tmp[n++] = (char)('0' + (v % 10u));
        v /= 10u;
    } while (v != 0);
    for (size_t i = 0; i < n; i++) dst[i] = tmp[n - 1 - i];
    return n;
}

/* ---------- HTTP Request (`Request`) — Zero-Alloc Stack & Lazy Header Fast Path ---------- */

#define GRACE_REQ_INLINE_PARAMS 8
#define GRACE_REQ_INLINE_METHOD 16
#define GRACE_REQ_INLINE_PATH   256
#define GRACE_REQ_OWN_METHOD    (1u << 0)
#define GRACE_REQ_OWN_PATH      (1u << 1)
#define GRACE_REQ_OWN_QUERY     (1u << 2)
#define GRACE_REQ_OWN_BODY      (1u << 3)
#define GRACE_REQ_OWN_REMOTE    (1u << 4)

typedef struct {
    const char *k; size_t klen;
    const char *v; size_t vlen;
} GraceHttpSliceKV;

typedef struct {
    char *method;
    char *path;
    size_t path_len;
    char *raw_query;
    char *body;
    size_t body_len;
    char *remote_addr;
    uint32_t remote_ipv4;
    const char *raw_hdrs;
    size_t raw_hdrs_len;
    uint8_t own_flags;
    uint8_t method_kind; /* 1=GET, 2=POST, 3=PUT, 4=DELETE, 5=PATCH, 6=HEAD, 7=OPTIONS, 0=OTHER */
    size_t inline_plen;
    GraceHttpSliceKV inline_params[GRACE_REQ_INLINE_PARAMS];
    char inline_method[GRACE_REQ_INLINE_METHOD];
    char inline_path[GRACE_REQ_INLINE_PATH];
    GraceHttpKV *headers; size_t hlen, hcap;
    GraceHttpKV *params;  size_t plen, pcap;
    GraceHttpKV *queries; size_t qlen, qcap;
} GraceHttpReq;

static inline uint8_t grace_http_method_kind_n(const char *m, size_t n) {
    if (n == 3 && m[0] == 'G' && m[1] == 'E' && m[2] == 'T') return 1;
    if (n == 4 && m[0] == 'P' && m[1] == 'O' && m[2] == 'S' && m[3] == 'T') return 2;
    if (n == 3 && m[0] == 'P' && m[1] == 'U' && m[2] == 'T') return 3;
    if (n == 6 && memcmp(m, "DELETE", 6) == 0) return 4;
    if (n == 5 && memcmp(m, "PATCH", 5) == 0) return 5;
    if (n == 4 && memcmp(m, "HEAD", 4) == 0) return 6;
    if (n == 7 && memcmp(m, "OPTIONS", 7) == 0) return 7;
    return 0;
}

static void grace_http_req_free(GraceHttpReq *r) {
    if (!r) return;
    if (r->own_flags & GRACE_REQ_OWN_METHOD) free(r->method);
    if (r->own_flags & GRACE_REQ_OWN_PATH)   free(r->path);
    if (r->own_flags & GRACE_REQ_OWN_QUERY)  free(r->raw_query);
    if (r->own_flags & GRACE_REQ_OWN_BODY)   free(r->body);
    if (r->own_flags & GRACE_REQ_OWN_REMOTE) free(r->remote_addr);
    if (r->headers) grace_http_kv_free(r->headers, r->hlen);
    if (r->params)  grace_http_kv_free(r->params, r->plen);
    if (r->queries) grace_http_kv_free(r->queries, r->qlen);
}

char *grace_http_req_method(GraceHttpReq *r)      { return grace_http_dup(r ? r->method : ""); }
char *grace_http_req_path(GraceHttpReq *r)        { return grace_http_dup(r ? r->path : ""); }
char *grace_http_req_raw_query(GraceHttpReq *r)   { return grace_http_dup(r ? r->raw_query : ""); }
char *grace_http_req_body(GraceHttpReq *r)        { return grace_http_dup_n(r ? r->body : "", r ? r->body_len : 0); }
char *grace_http_req_remote_addr(GraceHttpReq *r) {
    if (!r) return grace_http_dup_n("", 0);
    if (r->remote_addr) return grace_http_dup(r->remote_addr);
    if (r->remote_ipv4 == 0) return grace_http_dup("127.0.0.1");
    uint8_t b[4];
    memcpy(b, &r->remote_ipv4, 4);
    char buf[24];
    snprintf(buf, sizeof(buf), "%u.%u.%u.%u", (unsigned)b[0], (unsigned)b[1], (unsigned)b[2], (unsigned)b[3]);
    return grace_http_dup(buf);
}

char *grace_http_req_param(GraceHttpReq *r, const char *name) {
    if (!r || !name) return grace_http_dup_n("", 0);
    size_t nlen = strlen(name);
    for (size_t i = 0; i < r->inline_plen; i++) {
        if (r->inline_params[i].klen == nlen && memcmp(r->inline_params[i].k, name, nlen) == 0) {
            const char *v = r->inline_params[i].v;
            size_t vl = r->inline_params[i].vlen;
            if (memchr(v, '%', vl) != NULL) return grace_url_decode_inner(v, vl, 0);
            return grace_http_dup_n(v, vl);
        }
    }
    for (size_t i = 0; i < r->plen; i++) {
        if (strcmp(r->params[i].k, name) == 0) return grace_http_dup(r->params[i].v);
    }
    return grace_http_dup_n("", 0);
}

char *grace_http_req_query(GraceHttpReq *r, const char *name) {
    if (!r || !name) return grace_http_dup_n("", 0);
    for (size_t i = 0; i < r->qlen; i++) {
        if (strcmp(r->queries[i].k, name) == 0) return grace_http_dup(r->queries[i].v);
    }
    return grace_http_dup_n("", 0);
}

char *grace_http_req_query_or(GraceHttpReq *r, const char *name, const char *def) {
    if (!r || !name) return grace_http_dup(def);
    for (size_t i = 0; i < r->qlen; i++) {
        if (strcmp(r->queries[i].k, name) == 0) return grace_http_dup(r->queries[i].v);
    }
    return grace_http_dup(def);
}

int64_t grace_http_req_query_i64(GraceHttpReq *r, const char *name, int64_t def) {
    if (!r || !name) return def;
    for (size_t i = 0; i < r->qlen; i++) {
        if (strcmp(r->queries[i].k, name) == 0) {
            const char *v = r->queries[i].v;
            if (!v || !v[0]) return def;
            char *end = NULL;
            long long val = strtoll(v, &end, 10);
            if (end == v) return def;
            return (int64_t)val;
        }
    }
    return def;
}

char *grace_http_req_header(GraceHttpReq *r, const char *name) {
    if (!r || !name) return grace_http_dup_n("", 0);
    for (size_t i = 0; i < r->hlen; i++) {
        if (grace_ascii_ieq(r->headers[i].k, name)) return grace_http_dup(r->headers[i].v);
    }
    if (r->raw_hdrs && r->raw_hdrs_len > 0) {
        size_t nlen = strlen(name);
        const char *hp = r->raw_hdrs;
        const char *end = hp + r->raw_hdrs_len;
        while (hp < end) {
            const char *nl = (const char *)memchr(hp, '\n', (size_t)(end - hp));
            const char *le = nl ? nl : end;
            if (le > hp && le[-1] == '\r') le--;
            const char *col = (const char *)memchr(hp, ':', (size_t)(le - hp));
            if (col && (size_t)(col - hp) == nlen && grace_ascii_nieq(hp, name, nlen)) {
                const char *vs = col + 1;
                while (vs < le && (*vs == ' ' || *vs == '\t')) vs++;
                const char *ve = le;
                while (ve > vs && (ve[-1] == ' ' || ve[-1] == '\t')) ve--;
                return grace_http_dup_n(vs, (size_t)(ve - vs));
            }
            if (!nl) break;
            hp = nl + 1;
        }
    }
    return grace_http_dup_n("", 0);
}

static char *grace_http_extract_cookie_val(const char *p, const char *limit, const char *name, size_t nlen) {
    while (p < limit && *p) {
        while (p < limit && (*p == ' ' || *p == ';' || *p == '\t')) p++;
        if (p >= limit || !*p) break;
        const char *semi = (const char *)memchr(p, ';', (size_t)(limit - p));
        const char *end = semi ? semi : limit;
        const char *eq = (const char *)memchr(p, '=', (size_t)(end - p));
        if (eq) {
            size_t klen = (size_t)(eq - p);
            while (klen > 0 && (p[klen - 1] == ' ' || p[klen - 1] == '\t')) klen--;
            if (klen == nlen && memcmp(p, name, nlen) == 0) {
                const char *vs = eq + 1;
                while (vs < end && (*vs == ' ' || *vs == '\t')) vs++;
                const char *ve = end;
                while (ve > vs && (ve[-1] == ' ' || ve[-1] == '\t')) ve--;
                return grace_http_dup_n(vs, (size_t)(ve - vs));
            }
        }
        if (!semi) break;
        p = semi + 1;
    }
    return NULL;
}

char *grace_http_req_cookie(GraceHttpReq *r, const char *name) {
    if (!r || !name || !name[0]) return grace_http_dup_n("", 0);
    size_t nlen = strlen(name);
    for (size_t i = 0; i < r->hlen; i++) {
        if (!grace_ascii_ieq(r->headers[i].k, "cookie")) continue;
        char *hit = grace_http_extract_cookie_val(r->headers[i].v, r->headers[i].v + strlen(r->headers[i].v), name, nlen);
        if (hit) return hit;
    }
    if (r->raw_hdrs && r->raw_hdrs_len > 0) {
        const char *hp = r->raw_hdrs;
        const char *end = hp + r->raw_hdrs_len;
        while (hp < end) {
            const char *nl = (const char *)memchr(hp, '\n', (size_t)(end - hp));
            const char *le = nl ? nl : end;
            if (le > hp && le[-1] == '\r') le--;
            const char *col = (const char *)memchr(hp, ':', (size_t)(le - hp));
            if (col && (size_t)(col - hp) == 6 && grace_ascii_nieq(hp, "cookie", 6)) {
                const char *vs = col + 1;
                while (vs < le && (*vs == ' ' || *vs == '\t')) vs++;
                char *hit = grace_http_extract_cookie_val(vs, le, name, nlen);
                if (hit) return hit;
            }
            if (!nl) break;
            hp = nl + 1;
        }
    }
    return grace_http_dup_n("", 0);
}

GraceJsonDoc *grace_http_req_json(GraceHttpReq *r) {
    return grace_json_parse((r && r->body) ? r->body : "");
}

/* ---------- HTTP Response Builder (`Response`) — Thread-Local Recycled Pool ---------- */

#define GRACE_RESP_INLINE_BODY 256

typedef struct GraceHttpResp {
    int64_t status;
    char *ctype;
    char *body;
    size_t body_len;
    GraceHttpKV *headers;
    size_t hlen, hcap;
    uint8_t ctype_owned;
    uint8_t body_owned;
    char inline_body[GRACE_RESP_INLINE_BODY];
    struct GraceHttpResp *pool_next;
} GraceHttpResp;

static _Thread_local GraceHttpResp *g_http_resp_pool = NULL;
static _Thread_local int g_http_resp_pool_n = 0;

static inline GraceHttpResp *grace_http_resp_alloc_raw(int64_t status, const char *ctype, int ctype_is_static, const char *body) {
    GraceHttpResp *r;
    if (g_http_resp_pool) {
        r = g_http_resp_pool;
        g_http_resp_pool = r->pool_next;
        g_http_resp_pool_n--;
    } else {
        r = (GraceHttpResp *)malloc(sizeof(GraceHttpResp));
        if (!r) grace_trap("oom", "failed to allocate HttpResp");
    }
    r->status = status > 0 ? status : 200;
    if (ctype_is_static) {
        r->ctype = (char *)ctype;
        r->ctype_owned = 0;
    } else {
        r->ctype = grace_http_dup(ctype ? ctype : "text/plain; charset=utf-8");
        r->ctype_owned = 1;
    }
    const char *bsrc = body ? body : "";
    size_t blen = strlen(bsrc);
    r->body_len = blen;
    if (blen < GRACE_RESP_INLINE_BODY) {
        memcpy(r->inline_body, bsrc, blen + 1);
        r->body = r->inline_body;
        r->body_owned = 0;
    } else {
        r->body = grace_http_dup_n(bsrc, blen);
        r->body_owned = 1;
    }
    r->headers = NULL;
    r->hlen = 0;
    r->hcap = 0;
    r->pool_next = NULL;
    return r;
}

static const char GRACE_CTYPE_HTML[] = "text/html; charset=utf-8";
static const char GRACE_CTYPE_JSON[] = "application/json; charset=utf-8";
static const char GRACE_CTYPE_TEXT[] = "text/plain; charset=utf-8";

GraceHttpResp *grace_http_resp_new(int64_t status, const char *ctype, const char *body) {
    return grace_http_resp_alloc_raw(status, ctype, 0, body);
}

GraceHttpResp *grace_http_resp_html(int64_t status, const char *body) {
    return grace_http_resp_alloc_raw(status, GRACE_CTYPE_HTML, 1, body);
}

GraceHttpResp *grace_http_resp_json(int64_t status, const char *body) {
    return grace_http_resp_alloc_raw(status, GRACE_CTYPE_JSON, 1, body);
}

GraceHttpResp *grace_http_resp_text(int64_t status, const char *body) {
    return grace_http_resp_alloc_raw(status, GRACE_CTYPE_TEXT, 1, body);
}

GraceHttpResp *grace_http_resp_empty(int64_t status) {
    return grace_http_resp_alloc_raw(status > 0 ? status : 204, "", 1, "");
}

GraceHttpResp *grace_http_resp_redirect(const char *location, int64_t status) {
    GraceHttpResp *r = grace_http_resp_alloc_raw(status > 0 ? status : 302, GRACE_CTYPE_TEXT, 1, "");
    if (location && location[0]) {
        grace_http_kv_push(&r->headers, &r->hlen, &r->hcap, "Location", location);
    }
    return r;
}

GraceHttpResp *grace_http_resp_set_status(GraceHttpResp *r, int64_t status) {
    if (r && status > 0) r->status = status;
    return r;
}

GraceHttpResp *grace_http_resp_header(GraceHttpResp *r, const char *k, const char *v) {
    if (r && k && k[0]) {
        grace_http_kv_push(&r->headers, &r->hlen, &r->hcap, k, v ? v : "");
    }
    return r;
}

GraceHttpResp *grace_http_resp_cookie(GraceHttpResp *r, const char *k, const char *v) {
    if (r && k && k[0]) {
        GraceStrBuilder *sb = grace_sb_with_capacity(64);
        grace_sb_push_str(sb, k);
        grace_sb_push_byte(sb, '=');
        grace_sb_push_str(sb, v ? v : "");
        grace_sb_push_str(sb, "; Path=/; HttpOnly; SameSite=Lax");
        char *val = grace_sb_finish(sb);
        grace_sb_free(sb);
        grace_http_kv_push(&r->headers, &r->hlen, &r->hcap, "Set-Cookie", val);
        free(val);
    }
    return r;
}

void grace_http_resp_free(GraceHttpResp *r) {
    if (!r) return;
    if (r->ctype_owned) free(r->ctype);
    if (r->body_owned)  free(r->body);
    if (r->headers)     grace_http_kv_free(r->headers, r->hlen);
    if (g_http_resp_pool_n < 4) {
        r->pool_next = g_http_resp_pool;
        g_http_resp_pool = r;
        g_http_resp_pool_n++;
    } else {
        free(r);
    }
}

/* ---------- Socket Send & Dynamic Router ---------- */

static void grace_http_send_all(grace_sock_t fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t off = 0;
    while (off < len) {
#ifdef __wasm__
    (void)fd; (void)p; (void)len;
    off = len;
    (void)off;
#elif defined(_WIN32)
        int chunk = (len - off > 65536u) ? 65536 : (int)(len - off);
        int n = send(fd, (const char *)(p + off), chunk, 0);
        if (n <= 0) break;
        off += (size_t)n;
#else
        ssize_t n = send(fd, p + off, len - off, 0);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            break;
        }
        off += (size_t)n;
#endif
    }
}

#ifdef MSG_NOSIGNAL
#define GRACE_SEND_FLAGS MSG_NOSIGNAL
#else
#define GRACE_SEND_FLAGS 0
#endif

typedef int64_t (*GraceHttpClosureFn)(void *, int64_t);
typedef int64_t (*GraceHttpClosure2Fn)(void *, int64_t, int64_t);
typedef int64_t (*GraceHttpClosure4Fn)(void *, int64_t, int64_t, int64_t, int64_t);

#define GRACE_ROUTE_HTTP 0
#define GRACE_ROUTE_WS   1
#define GRACE_ROUTE_SSE  2

typedef struct {
    char *method; /* "*" matches any */
    char *pattern;
    size_t pattern_len;
    char *ctype;
    char *body;
    size_t blen;
    int route_kind; /* 0 = HTTP, 1 = WS, 2 = SSE */
    uint8_t method_kind; /* 255="*", 1=GET, 2=POST, ... */
    uint8_t is_static_get;
    uint8_t single_tail_param; /* 1 if pattern is "<prefix>:<name>" with no slash after : */
    size_t static_prefix_len;
    const char *tail_param_name;
    size_t tail_param_name_len;
    GraceClosure *closure;    /* NULL for static inline route */
    GraceClosure *trampoline; /* Pure-Grace WS/SSE trampoline closure */
    char *baked_ka;
    size_t baked_ka_len;
    char *baked_close;
    size_t baked_close_len;
} GraceHttpRoute;

static void grace_http_route_analyze(GraceHttpRoute *r) {
    if (!r || !r->method || !r->pattern) return;
    r->method_kind = (strcmp(r->method, "*") == 0) ? 255u : grace_http_method_kind_n(r->method, strlen(r->method));
    r->single_tail_param = 0;
    r->static_prefix_len = 0;
    r->tail_param_name = NULL;
    r->tail_param_name_len = 0;
    if (strchr(r->pattern, '*') != NULL) return;
    const char *colon = strchr(r->pattern, ':');
    if (colon && colon > r->pattern && colon[-1] == '/' && strchr(colon + 1, '/') == NULL && strchr(colon + 1, ':') == NULL && colon[1] != '\0') {
        r->single_tail_param = 1;
        r->static_prefix_len = (size_t)(colon - r->pattern);
        r->tail_param_name = colon + 1;
        r->tail_param_name_len = strlen(colon + 1);
    }
}

struct GraceHttpWorker;
struct GraceStreamPool;

typedef GraceHttpResp *(*GraceHttpUiHookFn)(void *ctx, GraceHttpReq *req);

typedef struct GraceHttpServer {
    GraceHttpRoute *routes;
    size_t rlen;
    size_t rcap;
    int has_upgrades;
    char *static_dir;
    char *cors_origin;
    int logger_enabled;
    int64_t num_workers; /* 0 = auto */
    GraceClosure *tls_handler;
    int64_t tls_cfg_ptr;
    GraceHttpUiHookFn ui_rpc_fn;
    GraceHttpUiHookFn ui_ssr_fn;
    void *ui_ctx;
    grace_sock_t listen_fd;
    int64_t bound_port;
    atomic_int stop_flag;
    atomic_int active_conns;
    int bg_running;
    int n_workers;
    struct GraceHttpWorker *workers;
    struct GraceStreamPool *stream_pool;
#ifdef __wasm__
    int bg_thread;
#elif defined(_WIN32)
    HANDLE bg_thread;
#else
    pthread_t bg_thread;
#endif
} GraceHttpServer;

GraceHttpServer *grace_http_new(void) {
    GraceHttpServer *s = (GraceHttpServer *)calloc(1, sizeof(GraceHttpServer));
    if (!s) grace_trap("oom", "failed to allocate HttpServer");
    s->listen_fd = GRACE_INVALID_SOCK;
    return s;
}

void grace_http_set_ui_hooks(GraceHttpServer *s, GraceHttpUiHookFn rpc_fn, GraceHttpUiHookFn ssr_fn, void *ctx) {
    if (!s) return;
    s->ui_rpc_fn = rpc_fn;
    s->ui_ssr_fn = ssr_fn;
    s->ui_ctx = ctx;
}

static GraceHttpRoute *grace_http_alloc_route(GraceHttpServer *s) {
    if (s->rlen >= s->rcap) {
        size_t ncap = s->rcap == 0 ? 16 : s->rcap * 2;
        s->routes = (GraceHttpRoute *)realloc(s->routes, ncap * sizeof(GraceHttpRoute));
        s->rcap = ncap;
    }
    GraceHttpRoute *r = &s->routes[s->rlen++];
    memset(r, 0, sizeof(*r));
    return r;
}

void grace_http_route(GraceHttpServer *s, const char *method, const char *pattern, int64_t handler_fn) {
    if (!s || !pattern) return;
    GraceHttpRoute *r = grace_http_alloc_route(s);
    r->method = grace_http_dup((method && method[0]) ? method : "*");
    r->pattern = grace_http_dup(pattern);
    r->pattern_len = strlen(r->pattern);
    r->route_kind = GRACE_ROUTE_HTTP;
    r->is_static_get = 0;
    r->closure = (GraceClosure *)(uintptr_t)handler_fn;
    grace_http_route_analyze(r);
}

void grace_http_route_upgrade(
    GraceHttpServer *s, int64_t kind, const char *pattern, int64_t user_closure, int64_t trampoline_closure
) {
    if (!s || !pattern) return;
    GraceHttpRoute *r = grace_http_alloc_route(s);
    r->method = grace_http_dup(kind == GRACE_ROUTE_WS ? "GET" : "*");
    r->pattern = grace_http_dup(pattern);
    r->pattern_len = strlen(r->pattern);
    r->route_kind = (int)kind;
    r->is_static_get = 0;
    r->closure = (GraceClosure *)(uintptr_t)user_closure;
    r->trampoline = (GraceClosure *)(uintptr_t)trampoline_closure;
    grace_http_route_analyze(r);
    s->has_upgrades = 1;
}

void grace_http_workers(GraceHttpServer *s, int64_t n) {
    if (!s) return;
    if (n < 1) n = 1;
    if (n > 64) n = 64;
    s->num_workers = n;
}

void grace_http_set_tls_hook(GraceHttpServer *s, int64_t tls_closure, int64_t tls_cfg_ptr) {
    if (!s) return;
    s->tls_handler = (GraceClosure *)(uintptr_t)tls_closure;
    s->tls_cfg_ptr = tls_cfg_ptr;
}

int64_t grace_http_call_2arg(int64_t closure_ptr, int64_t a0, int64_t a1) {
    GraceClosure *cl = (GraceClosure *)(uintptr_t)closure_ptr;
    if (!cl || !cl->fn) return 0;
    GraceHttpClosure2Fn fn = (GraceHttpClosure2Fn)cl->fn;
    return fn(cl->env, a0, a1);
}

void grace_http_add_route(GraceHttpServer *s, const char *path, const char *ctype, const char *body) {
    if (!s || !path) return;
    GraceHttpRoute *r = grace_http_alloc_route(s);
    r->method = grace_http_dup("GET");
    r->pattern = grace_http_dup(path);
    r->pattern_len = strlen(r->pattern);
    r->ctype = grace_http_dup(ctype ? ctype : "text/plain; charset=utf-8");
    r->body = grace_http_dup(body ? body : "");
    r->blen = strlen(r->body);
    r->route_kind = GRACE_ROUTE_HTTP;
    r->is_static_get = (strchr(r->pattern, ':') == NULL && strchr(r->pattern, '*') == NULL) ? 1u : 0u;
    grace_http_route_analyze(r);
}

void grace_http_get_html(GraceHttpServer *s, const char *path, const char *body) {
    grace_http_add_route(s, path, "text/html; charset=utf-8", body);
}

void grace_http_get_json(GraceHttpServer *s, const char *path, const char *body) {
    grace_http_add_route(s, path, "application/json; charset=utf-8", body);
}

void grace_http_get_text(GraceHttpServer *s, const char *path, const char *body) {
    grace_http_add_route(s, path, "text/plain; charset=utf-8", body);
}

void grace_http_static_dir(GraceHttpServer *s, const char *dir) {
    if (!s || !dir) return;
    free(s->static_dir);
    s->static_dir = grace_http_dup(dir);
}

void grace_http_cors(GraceHttpServer *s, const char *allow_origin) {
    if (!s) return;
    free(s->cors_origin);
    s->cors_origin = (allow_origin && allow_origin[0]) ? grace_http_dup(allow_origin) : NULL;
}

void grace_http_logger(GraceHttpServer *s, int64_t enabled) {
    if (s) s->logger_enabled = enabled ? 1 : 0;
}

static int grace_http_match_pattern(const char *pat, const char *path, GraceHttpReq *req) {
    if (strcmp(pat, path) == 0) return 1;
    const char *pp = pat;
    const char *rp = path;
    if (*pp == '/') pp++;
    if (*rp == '/') rp++;
    size_t saved_plen = req->plen;
    size_t saved_iplen = req->inline_plen;
    while (*pp || *rp) {
        const char *ps = strchr(pp, '/');
        size_t plen = ps ? (size_t)(ps - pp) : strlen(pp);
        if (plen > 0 && pp[0] == '*') {
            if (req->inline_plen < GRACE_REQ_INLINE_PARAMS) {
                req->inline_params[req->inline_plen].k = pp + 1;
                req->inline_params[req->inline_plen].klen = plen - 1;
                req->inline_params[req->inline_plen].v = rp;
                req->inline_params[req->inline_plen].vlen = strlen(rp);
                req->inline_plen++;
            } else {
                char *k = grace_http_dup_n(pp + 1, plen - 1);
                char *v = grace_url_decode_inner(rp, strlen(rp), 0);
                grace_http_kv_push(&req->params, &req->plen, &req->pcap, k, v);
                free(k); free(v);
            }
            return 1;
        }
        if (!*pp || !*rp) {
            req->inline_plen = saved_iplen;
            while (req->plen > saved_plen) {
                req->plen--;
                free(req->params[req->plen].k);
                free(req->params[req->plen].v);
            }
            return 0;
        }
        const char *rs = strchr(rp, '/');
        size_t rlen = rs ? (size_t)(rs - rp) : strlen(rp);
        if (plen > 0 && pp[0] == ':') {
            if (req->inline_plen < GRACE_REQ_INLINE_PARAMS) {
                req->inline_params[req->inline_plen].k = pp + 1;
                req->inline_params[req->inline_plen].klen = plen - 1;
                req->inline_params[req->inline_plen].v = rp;
                req->inline_params[req->inline_plen].vlen = rlen;
                req->inline_plen++;
            } else {
                char *k = grace_http_dup_n(pp + 1, plen - 1);
                char *v = grace_url_decode_inner(rp, rlen, 0);
                grace_http_kv_push(&req->params, &req->plen, &req->pcap, k, v);
                free(k); free(v);
            }
        } else if (plen != rlen || memcmp(pp, rp, plen) != 0) {
            req->inline_plen = saved_iplen;
            while (req->plen > saved_plen) {
                req->plen--;
                free(req->params[req->plen].k);
                free(req->params[req->plen].v);
            }
            return 0;
        }
        pp = ps ? (ps + 1) : (pp + plen);
        rp = rs ? (rs + 1) : (rp + rlen);
    }
    return 1;
}

static void grace_http_parse_query(const char *qs, GraceHttpReq *req) {
    if (!qs || !qs[0]) return;
    const char *p = qs;
    while (*p) {
        const char *amp = strchr(p, '&');
        size_t slen = amp ? (size_t)(amp - p) : strlen(p);
        if (slen > 0) {
            const char *eq = (const char *)memchr(p, '=', slen);
            if (eq) {
                char *k = grace_url_decode_inner(p, (size_t)(eq - p), 1);
                char *v = grace_url_decode_inner(eq + 1, slen - (size_t)(eq - p) - 1, 1);
                grace_http_kv_push(&req->queries, &req->qlen, &req->qcap, k, v);
                free(k);
                free(v);
            } else {
                char *k = grace_url_decode_inner(p, slen, 1);
                grace_http_kv_push(&req->queries, &req->qlen, &req->qcap, k, "");
                free(k);
            }
        }
        if (!amp) break;
        p = amp + 1;
    }
}

/* ---------- Unified Route Evaluator (Shared by Async HTTP/1.1, TLS 1.3 & HTTP/2) ---------- */

static void grace_http_parse_headers_text(const char *headers_raw, GraceHttpReq *req) {
    if (!headers_raw || !headers_raw[0]) return;
    const char *p = headers_raw;
    while (*p) {
        const char *nl = strchr(p, '\n');
        const char *le = nl ? nl : (p + strlen(p));
        if (le > p && le[-1] == '\r') le--;
        const char *col = (const char *)memchr(p, ':', (size_t)(le - p));
        if (col) {
            char *k = grace_http_dup_n(p, (size_t)(col - p));
            const char *vs = col + 1;
            while (vs < le && (*vs == ' ' || *vs == '\t')) vs++;
            const char *ve = le;
            while (ve > vs && (ve[-1] == ' ' || ve[-1] == '\t')) ve--;
            char *v = grace_http_dup_n(vs, (size_t)(ve - vs));
            grace_http_kv_push(&req->headers, &req->hlen, &req->hcap, k, v);
            free(k);
            free(v);
        }
        if (!nl) break;
        p = nl + 1;
    }
}

#ifdef __wasm__
GraceHttpResp *grace_http_eval_raw(
    GraceHttpServer *s, const char *method, const char *raw_target,
    const char *raw_hdrs, GraceBytes *body, const char *remote_ip
) {
    (void)s; (void)method; (void)raw_target; (void)raw_hdrs; (void)body; (void)remote_ip;
    return grace_http_resp_new(501, "text/plain", "not supported in wasm");
}
int64_t grace_http_resp_get_status(GraceHttpResp *r) { return r ? r->status : 500; }
char *grace_http_resp_get_ctype(GraceHttpResp *r) { return grace_http_dup((r && r->ctype) ? r->ctype : ""); }
GraceBytes *grace_http_resp_get_body_bytes(GraceHttpResp *r) {
    if (!r || !r->body || r->body_len == 0) return grace_bytes_new();
    GraceBytes *b = grace_bytes_with_capacity((int64_t)r->body_len);
    memcpy(b->data, r->body, r->body_len);
    b->len = (int64_t)r->body_len;
    return b;
}
char *grace_http_resp_get_extra_headers(GraceHttpResp *r) { (void)r; return grace_http_dup_n("", 0); }
int64_t grace_http_eval_h1_wire(GraceHttpServer *s, GraceBytes *rx, const char *remote_ip, GraceBytes *out_wire) {
    (void)s; (void)rx; (void)remote_ip; (void)out_wire; return -1;
}
int64_t grace_http_listen_host(GraceHttpServer *s, const char *host, int64_t port) { (void)s; (void)host; (void)port; return 1; }
int64_t grace_http_listen(GraceHttpServer *s, int64_t port) { (void)s; (void)port; return 1; }
int64_t grace_http_start_bg(GraceHttpServer *s, int64_t port) { (void)s; (void)port; return -1; }
int64_t grace_http_bound_port(GraceHttpServer *s) { return s ? s->bound_port : 0; }
void grace_http_stop(GraceHttpServer *s) { if (s) atomic_store(&s->stop_flag, 1); }
void grace_http_free(GraceHttpServer *s) {
    if (!s) return;
    for (size_t i = 0; i < s->rlen; i++) {
        free(s->routes[i].method); free(s->routes[i].pattern);
        free(s->routes[i].ctype);  free(s->routes[i].body);
    }
    free(s->routes); free(s->static_dir); free(s->cors_origin); free(s);
}
int64_t grace_http_serve_dir(int64_t port, const char *root_dir) { (void)port; (void)root_dir; return 1; }
typedef struct {
    int64_t status;
    char *body;
    size_t body_len;
    GraceHttpKV *headers;
    size_t hlen, hcap;
} GraceHttpClientResp;
GraceHttpClientResp *grace_http_client_request(const char *m, const char *u, const char *b, const char *c, const char *e) {
    (void)m; (void)u; (void)b; (void)c; (void)e;
    GraceHttpClientResp *res = (GraceHttpClientResp *)calloc(1, sizeof(GraceHttpClientResp));
    res->body = grace_http_dup_n("", 0);
    return res;
}
#else
static void grace_http_init_req_target(GraceHttpReq *req, const char *method, const char *raw_target, const char *remote_ip) {
    memset(req, 0, sizeof(*req));
    const char *ms = (method && method[0]) ? method : "GET";
    req->method = grace_http_dup(ms);
    req->method_kind = grace_http_method_kind_n(req->method, strlen(req->method));
    req->remote_addr = grace_http_dup((remote_ip && remote_ip[0]) ? remote_ip : "127.0.0.1");
    req->own_flags = GRACE_REQ_OWN_METHOD | GRACE_REQ_OWN_PATH | GRACE_REQ_OWN_QUERY | GRACE_REQ_OWN_REMOTE;
    const char *tgt = (raw_target && raw_target[0]) ? raw_target : "/";
    const char *qm = strchr(tgt, '?');
    if (qm) {
        req->raw_query = grace_http_dup(qm + 1);
        grace_http_parse_query(req->raw_query, req);
        req->path = grace_url_decode_inner(tgt, (size_t)(qm - tgt), 0);
    } else {
        req->raw_query = grace_http_dup_n("", 0);
        req->path = grace_url_decode_inner(tgt, strlen(tgt), 0);
    }
    req->path_len = strlen(req->path);
}

/* Zero-alloc stack GraceHttpReq initializer (zero mallocs for standard GET/POST routes!) */
static inline void grace_http_init_req_fast(
    GraceHttpReq *req,
    const char *mptr, size_t mlen,
    const char *tptr, size_t tlen,
    const char *hdrs_ptr, size_t hdrs_len,
    const char *body_ptr, size_t body_len,
    uint32_t remote_ipv4, const char *remote_ip_opt
) {
    req->own_flags = 0;
    req->method_kind = grace_http_method_kind_n(mptr, mlen);
    req->inline_plen = 0;
    req->headers = NULL; req->hlen = 0; req->hcap = 0;
    req->params  = NULL; req->plen = 0; req->pcap = 0;
    req->queries = NULL; req->qlen = 0; req->qcap = 0;
    req->raw_hdrs = hdrs_ptr;
    req->raw_hdrs_len = hdrs_len;
    req->remote_ipv4 = remote_ipv4;
    req->remote_addr = (char *)remote_ip_opt; /* NULL -> lazy inet_ntop */

    if (mlen < GRACE_REQ_INLINE_METHOD) {
        memcpy(req->inline_method, mptr, mlen);
        req->inline_method[mlen] = '\0';
        req->method = req->inline_method;
    } else {
        req->method = grace_http_dup_n(mptr, mlen);
        req->own_flags |= GRACE_REQ_OWN_METHOD;
    }

    const char *qm = (const char *)memchr(tptr, '?', tlen);
    size_t plen = qm ? (size_t)(qm - tptr) : tlen;
    if (qm) {
        size_t qlen = tlen - plen - 1;
        req->raw_query = grace_http_dup_n(qm + 1, qlen);
        req->own_flags |= GRACE_REQ_OWN_QUERY;
        grace_http_parse_query(req->raw_query, req);
    } else {
        req->raw_query = (char *)"";
    }

    if (plen < GRACE_REQ_INLINE_PATH && memchr(tptr, '%', plen) == NULL) {
        memcpy(req->inline_path, tptr, plen);
        req->inline_path[plen] = '\0';
        req->path = req->inline_path;
        req->path_len = plen;
    } else {
        req->path = grace_url_decode_inner(tptr, plen, 0);
        req->path_len = strlen(req->path);
        req->own_flags |= GRACE_REQ_OWN_PATH;
    }

    if (body_len == 0) {
        req->body = (char *)"";
        req->body_len = 0;
    } else {
        req->body = grace_http_dup_n(body_ptr, body_len);
        req->body_len = body_len;
        req->own_flags |= GRACE_REQ_OWN_BODY;
    }
}

static GraceHttpResp *grace_http_load_static_resp(const char *full_path, int64_t status) {
    FILE *f = fopen(full_path, "rb");
    if (!f) return NULL;
    struct stat st;
    if (stat(full_path, &st) != 0 || !S_ISREG(st.st_mode)) { fclose(f); return NULL; }
    size_t sz = (size_t)st.st_size;
    GraceHttpResp *r = (GraceHttpResp *)calloc(1, sizeof(GraceHttpResp));
    if (!r) { fclose(f); grace_trap("oom", "failed to allocate static HttpResp"); }
    r->status = status;
    r->ctype = grace_http_dup(grace_mime_type(full_path));
    r->ctype_owned = 1;
    r->body = (char *)malloc(sz + 1);
    if (!r->body) { fclose(f); grace_trap("oom", "failed to allocate static body"); }
    r->body_len = sz > 0 ? fread(r->body, 1, sz, f) : 0;
    r->body[r->body_len] = '\0';
    r->body_owned = 1;
    fclose(f);
    return r;
}

static GraceHttpResp *grace_http_dispatch_req(GraceHttpServer *s, GraceHttpReq *req, int *out_head_only) {
    int head_only = (req->method_kind == 6);
    if (out_head_only) *out_head_only = head_only;
    int64_t t0 = s->logger_enabled ? grace_time_now_ns() : 0;
    GraceHttpResp *resp = NULL;

    if (__builtin_expect(memchr(req->path, '.', req->path_len) != NULL && strstr(req->path, "..") != NULL, 0)) {
        resp = grace_http_resp_new(403, "text/plain", "Forbidden\n");
    } else if (__builtin_expect(s->cors_origin != NULL && req->method_kind == 7, 0)) {
        resp = grace_http_resp_new(204, "", "");
    } else {
        for (size_t i = 0; i < s->rlen; i++) {
            GraceHttpRoute *rt = &s->routes[i];
            if (rt->route_kind != GRACE_ROUTE_HTTP) continue;
            int method_ok = (rt->method_kind == 255u) ||
                            (rt->method_kind != 0 && rt->method_kind == req->method_kind) ||
                            (head_only && rt->method_kind == 1u) ||
                            (rt->method_kind == 0 && strcmp(rt->method, req->method) == 0);
            if (!method_ok) continue;
            int matched = 0;
            if (rt->is_static_get) {
                matched = (req->path_len == rt->pattern_len && memcmp(req->path, rt->pattern, rt->pattern_len) == 0);
            } else if (rt->single_tail_param) {
                size_t pfx = rt->static_prefix_len;
                if (req->path_len > pfx && memcmp(req->path, rt->pattern, pfx) == 0 &&
                    memchr(req->path + pfx, '/', req->path_len - pfx) == NULL) {
                    req->inline_params[0].k = rt->tail_param_name;
                    req->inline_params[0].klen = rt->tail_param_name_len;
                    req->inline_params[0].v = req->path + pfx;
                    req->inline_params[0].vlen = req->path_len - pfx;
                    req->inline_plen = 1;
                    matched = 1;
                }
            } else {
                matched = grace_http_match_pattern(rt->pattern, req->path, req);
            }
            if (matched) {
                if (rt->closure && rt->closure->fn) {
                    GraceHttpClosureFn fn = (GraceHttpClosureFn)rt->closure->fn;
                    int64_t raw_resp = fn(rt->closure->env, (int64_t)(uintptr_t)req);
                    resp = (GraceHttpResp *)(uintptr_t)raw_resp;
                    if (!resp) resp = grace_http_resp_new(204, "", "");
                } else {
                    resp = grace_http_resp_alloc_raw(200, rt->ctype ? rt->ctype : "text/plain; charset=utf-8", 1, rt->body ? rt->body : "");
                }
                break;
            }
        }
        if (!resp && s->ui_rpc_fn && req->path_len > 6 && memcmp(req->path, "/_rpc/", 6) == 0) {
            resp = s->ui_rpc_fn(s->ui_ctx, req);
        }
        if (!resp && s->static_dir && (strcmp(req->method, "GET") == 0 || head_only)) {
            char clean_path[1024];
            size_t rlen = strlen(req->path);
            if (rlen >= sizeof(clean_path)) rlen = sizeof(clean_path) - 1;
            memcpy(clean_path, req->path, rlen);
            clean_path[rlen] = '\0';
            while (rlen > 1 && clean_path[rlen - 1] == '/') clean_path[--rlen] = '\0';

            char full[2048];
            if (s->ui_ssr_fn) {
                /* Live SSR server mode: serve exact static asset files (`/app.wasm`, `/grace_web.js`, etc.)
                 * while routing `/` and clean document paths through live per-request SSR! */
                if (strcmp(clean_path, "/") != 0) {
                    snprintf(full, sizeof(full), "%s%s", s->static_dir, clean_path);
                    struct stat st;
                    if (stat(full, &st) == 0 && S_ISREG(st.st_mode)) {
                        resp = grace_http_load_static_resp(full, 200);
                    }
                }
            } else {
                if (strcmp(clean_path, "/") == 0) {
                    snprintf(full, sizeof(full), "%s/index.html", s->static_dir);
                } else {
                    snprintf(full, sizeof(full), "%s%s", s->static_dir, clean_path);
                }
                struct stat st;
                if (stat(full, &st) == 0 && S_ISDIR(st.st_mode)) {
                    size_t fl = strlen(full);
                    snprintf(full + fl, sizeof(full) - fl, "/index.html");
                }
                if (stat(full, &st) == 0 && S_ISREG(st.st_mode)) {
                    resp = grace_http_load_static_resp(full, 200);
                } else if (strcmp(clean_path, "/") != 0) {
                    /* Clean URL fallback: `/foo` -> `<dir>/foo.html` */
                    snprintf(full, sizeof(full), "%s%s.html", s->static_dir, clean_path);
                    if (stat(full, &st) == 0 && S_ISREG(st.st_mode)) {
                        resp = grace_http_load_static_resp(full, 200);
                    }
                }
                if (!resp) {
                    snprintf(full, sizeof(full), "%s/404.html", s->static_dir);
                    if (stat(full, &st) == 0 && S_ISREG(st.st_mode)) {
                        resp = grace_http_load_static_resp(full, 404);
                    } else {
                        /* Dev SPA fallback when no 404.html is present and request has no file extension */
                        const char *slash = strrchr(clean_path, '/');
                        const char *base = slash ? slash + 1 : clean_path;
                        if (!strchr(base, '.')) {
                            snprintf(full, sizeof(full), "%s/index.html", s->static_dir);
                            if (stat(full, &st) == 0 && S_ISREG(st.st_mode)) {
                                resp = grace_http_load_static_resp(full, 200);
                            }
                        }
                    }
                }
            }
        }
        if (!resp && s->ui_ssr_fn && (strcmp(req->method, "GET") == 0 || head_only)) {
            resp = s->ui_ssr_fn(s->ui_ctx, req);
        }
        if (!resp) {
            resp = grace_http_resp_new(404, "text/plain; charset=utf-8", "404 Not Found\n");
        }
    }

    if (s->logger_enabled) {
        double ms = (double)(grace_time_now_ns() - t0) / 1e6;
        fprintf(stderr, "[HTTP] %s %s -> %lld (%.2f ms)\n", req->method, req->path, (long long)resp->status, ms);
    }
    return resp;
}

/* Exposed bridge for pure-Grace TLS 1.3 (HTTP/1.1 & HTTP/2) servers */
GraceHttpResp *grace_http_eval_raw(
    GraceHttpServer *s, const char *method, const char *raw_target,
    const char *headers_raw, GraceBytes *body, const char *remote_ip
) {
    if (!s) return grace_http_resp_new(500, "text/plain", "Internal Server Error\n");
    GraceHttpReq req;
    grace_http_init_req_target(&req, method, raw_target, remote_ip);
    grace_http_parse_headers_text(headers_raw, &req);
    if (body && body->len > 0) {
        req.body = grace_http_dup_n((const char *)body->data, (size_t)body->len);
        req.body_len = (size_t)body->len;
        req.own_flags |= GRACE_REQ_OWN_BODY;
    } else {
        req.body = (char *)"";
        req.body_len = 0;
    }
    int head_only = 0;
    GraceHttpResp *resp = grace_http_dispatch_req(s, &req, &head_only);
    if (head_only && resp) {
        resp->body_len = 0;
        if (resp->body) resp->body[0] = '\0';
    }
    if (resp && s->cors_origin && s->cors_origin[0]) {
        grace_http_kv_push(&resp->headers, &resp->hlen, &resp->hcap, "Access-Control-Allow-Origin", s->cors_origin);
        grace_http_kv_push(&resp->headers, &resp->hlen, &resp->hcap, "Access-Control-Allow-Methods", "GET, POST, PUT, PATCH, DELETE, OPTIONS");
        grace_http_kv_push(&resp->headers, &resp->hlen, &resp->hcap, "Access-Control-Allow-Headers", "Content-Type, Authorization, X-Requested-With");
    }
    grace_http_req_free(&req);
    return resp;
}

int64_t grace_http_resp_get_status(GraceHttpResp *r) { return r ? r->status : 500; }
char *grace_http_resp_get_ctype(GraceHttpResp *r) { return grace_http_dup((r && r->ctype) ? r->ctype : ""); }
GraceBytes *grace_http_resp_get_body_bytes(GraceHttpResp *r) {
    if (!r || !r->body || r->body_len == 0) return grace_bytes_new();
    GraceBytes *b = grace_bytes_with_capacity((int64_t)r->body_len);
    memcpy(b->data, r->body, r->body_len);
    b->len = (int64_t)r->body_len;
    return b;
}
char *grace_http_resp_get_extra_headers(GraceHttpResp *r) {
    if (!r || r->hlen == 0) return grace_http_dup_n("", 0);
    GraceStrBuilder *sb = grace_sb_with_capacity(256);
    for (size_t i = 0; i < r->hlen; i++) {
        grace_sb_push_str(sb, r->headers[i].k);
        grace_sb_push_mem(sb, ": ", 2);
        grace_sb_push_str(sb, r->headers[i].v);
        grace_sb_push_mem(sb, "\r\n", 2);
    }
    char *out = grace_sb_finish(sb);
    grace_sb_free(sb);
    return out;
}

int64_t grace_http_match_upgrade_raw(
    GraceHttpServer *s, const char *method, const char *raw_target,
    const char *headers_raw, GraceBytes *body, const char *remote_ip, GraceVec *out_meta
) {
    if (!s || !out_meta) return 0;
    GraceHttpReq *req = (GraceHttpReq *)calloc(1, sizeof(GraceHttpReq));
    if (!req) return 0;
    grace_http_init_req_target(req, method, raw_target, remote_ip);
    grace_http_parse_headers_text(headers_raw, req);
    if (body && body->len > 0) {
        req->body = grace_http_dup_n((const char *)body->data, (size_t)body->len);
        req->body_len = (size_t)body->len;
        req->own_flags |= GRACE_REQ_OWN_BODY;
    } else {
        req->body = (char *)"";
        req->body_len = 0;
    }
    for (size_t i = 0; i < s->rlen; i++) {
        GraceHttpRoute *rt = &s->routes[i];
        if (rt->route_kind == GRACE_ROUTE_HTTP) continue;
        int method_ok = (strcmp(rt->method, "*") == 0) || (strcmp(rt->method, req->method) == 0);
        if (!method_ok) continue;
        if (grace_http_match_pattern(rt->pattern, req->path, req)) {
            /* Materialize inline params onto heap since req outlives caller for upgrade */
            for (size_t pi = 0; pi < req->inline_plen; pi++) {
                char *pk = grace_http_dup_n(req->inline_params[pi].k, req->inline_params[pi].klen);
                char *pv = grace_url_decode_inner(req->inline_params[pi].v, req->inline_params[pi].vlen, 0);
                grace_http_kv_push(&req->params, &req->plen, &req->pcap, pk, pv);
                free(pk); free(pv);
            }
            req->inline_plen = 0;
            grace_vec_clear(out_meta);
            grace_vec_push(out_meta, (int64_t)rt->route_kind);
            grace_vec_push(out_meta, (int64_t)(uintptr_t)req);
            grace_vec_push(out_meta, (int64_t)(uintptr_t)rt->closure);
            return 1;
        }
    }
    grace_http_req_free(req);
    free(req);
    return 0;
}

void grace_http_req_free_raw(int64_t req_ptr) {
    GraceHttpReq *req = (GraceHttpReq *)(uintptr_t)req_ptr;
    if (!req) return;
    grace_http_req_free(req);
    free(req);
}

/* ---------- High-Concurrency Slab-Allocated Async Event-Loop Engine ---------- */
/* Architecture:
 * - Multi-worker shared-nothing `GraceEventLoop` (`io_uring` / `epoll` / `kqueue` / `WSAPoll`)
 * - Compact ~88-byte `GraceHttpSlot` slab per connection; ZERO heap buffers while idle!
 * - Thread-local 8 KiB active I/O buffer pool (returned immediately when idle)
 *   -> 100,000 concurrent keep-alive connections in ~9 MiB RAM, zero threads/conn, zero GC pauses!
 * - Pre-baked zero-copy wire buffers for static routes; 1-syscall stack writes for dynamic routes.
 */

#define GRACE_IO_BUF_SZ        8192u
#define GRACE_IO_POOL_MAX      128
#define GRACE_SMALL_TX_SZ      512u
#define GRACE_SMALL_TX_MAX     64
#define GRACE_URING_FAST_MAX   64u

typedef struct {
    char *items[GRACE_IO_POOL_MAX];
    int count;
    char *small_slab;
    char *small_items[GRACE_SMALL_TX_MAX];
    int small_count;
} GraceIoBufPool;

static inline char *grace_iobuf_acquire(GraceIoBufPool *p, uint32_t *out_cap) {
    *out_cap = GRACE_IO_BUF_SZ;
    if (p->count > 0) return p->items[--p->count];
    return (char *)malloc(GRACE_IO_BUF_SZ + 1);
}

static inline char *grace_iobuf_acquire_small(GraceIoBufPool *p, uint32_t *out_cap) {
    if (__builtin_expect(!p->small_slab, 0)) {
        p->small_slab = (char *)malloc((size_t)GRACE_SMALL_TX_MAX * GRACE_SMALL_TX_SZ);
        if (p->small_slab) {
            for (int i = 0; i < GRACE_SMALL_TX_MAX; i++) {
                p->small_items[i] = p->small_slab + (size_t)i * GRACE_SMALL_TX_SZ;
            }
            p->small_count = GRACE_SMALL_TX_MAX;
        }
    }
    if (__builtin_expect(p->small_count > 0, 1)) {
        *out_cap = GRACE_SMALL_TX_SZ;
        return p->small_items[--p->small_count];
    }
    return grace_iobuf_acquire(p, out_cap);
}

static inline void grace_iobuf_release(GraceIoBufPool *p, char *buf, uint32_t cap) {
    if (!buf) return;
    if (cap == GRACE_SMALL_TX_SZ) {
        if (p->small_count < GRACE_SMALL_TX_MAX) p->small_items[p->small_count++] = buf;
        return;
    }
    if (cap == GRACE_IO_BUF_SZ && p->count < GRACE_IO_POOL_MAX) {
        p->items[p->count++] = buf;
    } else {
        free(buf);
    }
}

static void grace_iobuf_pool_free(GraceIoBufPool *p) {
    for (int i = 0; i < p->count; i++) free(p->items[i]);
    p->count = 0;
    free(p->small_slab);
    p->small_slab = NULL;
    p->small_count = 0;
}

#define GRACE_SLOT_FREE    0u
#define GRACE_SLOT_IDLE    1u
#define GRACE_SLOT_READ    2u
#define GRACE_SLOT_WRITE   3u

#define GRACE_SF_CLOSE_AFTER   (1u << 0)
#define GRACE_SF_STATIC_WRITE  (1u << 1)
#define GRACE_SF_URING_FAST    (1u << 2)
#define GRACE_SF_RECV_INFLIGHT (1u << 3)
#define GRACE_SF_SEND_INFLIGHT (1u << 4)
#define GRACE_SF_CLOSING       (1u << 5)

/* Ultra-compact 56-byte connection slot (zero heap buffers while idle!) */
typedef struct {
    char *rbuf;               /* NULL when idle! Borrowed only while active */
    union {
        char *wbuf;           /* NULL when idle! Borrowed only while writing */
        const char *static_wptr;
    } tx;
    grace_sock_t fd;
    uint32_t next_free;
    uint32_t remote_ipv4;
    uint32_t last_active_s;
    uint32_t rlen;
    uint32_t rcap;
    uint32_t woff;
    uint32_t wlen;
    uint32_t wcap;
    uint8_t state;
    uint8_t flags;
    uint8_t _pad[2];
} GraceHttpSlot;

typedef struct GraceHttpWorker {
    GraceHttpServer *srv;
    grace_sock_t listen_fd;
    GraceEventLoop *ev;
    GraceHttpSlot *slots;
    uint32_t slot_cap;
    uint32_t free_head;
    uint32_t open_conns;
    uint32_t uring_fast_count;
    GraceIoBufPool pool;
    struct GraceStreamPool *stream_pool;
    atomic_int tls_busy;
    int tls_threads;
    int worker_idx;
#ifdef _WIN32
    HANDLE thread;
#else
    pthread_t thread;
#endif
    int thread_started;
} GraceHttpWorker;

static inline uint32_t grace_http_now_sec(void) {
    return (uint32_t)(grace_time_now_ns() / 1000000000LL);
}

static char *grace_http_find_crlfcrlf(const char *buf, size_t len) {
    const char *p = buf;
    const char *end = buf + len;
    while (p < end) {
        const char *nl = (const char *)memchr(p, '\n', (size_t)(end - p));
        if (!nl) return NULL;
        if (nl >= buf + 3 && nl[-1] == '\r' && nl[-2] == '\n' && nl[-3] == '\r') {
            return (char *)(nl - 3);
        }
        p = nl + 1;
    }
    return NULL;
}

static void grace_http_bake_static_routes(GraceHttpServer *s) {
    for (size_t i = 0; i < s->rlen; i++) {
        GraceHttpRoute *rt = &s->routes[i];
        if (rt->route_kind != GRACE_ROUTE_HTTP || rt->closure != NULL) continue;
        free(rt->baked_ka); rt->baked_ka = NULL; rt->baked_ka_len = 0;
        free(rt->baked_close); rt->baked_close = NULL; rt->baked_close_len = 0;

        for (int ka = 0; ka <= 1; ka++) {
            GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)rt->blen + 256);
            grace_sb_push_str(sb, "HTTP/1.1 200 OK\r\nContent-Type: ");
            grace_sb_push_str(sb, rt->ctype ? rt->ctype : "text/plain; charset=utf-8");
            grace_sb_push_str(sb, "\r\nContent-Length: ");
            grace_sb_push_i64(sb, (int64_t)rt->blen);
            grace_sb_push_str(sb, "\r\nX-Powered-By: Grace/0.2.16\r\n");
            if (s->cors_origin && s->cors_origin[0]) {
                grace_sb_push_str(sb, "Access-Control-Allow-Origin: ");
                grace_sb_push_str(sb, s->cors_origin);
                grace_sb_push_str(sb, "\r\nAccess-Control-Allow-Methods: GET, POST, PUT, PATCH, DELETE, OPTIONS\r\n"
                                      "Access-Control-Allow-Headers: Content-Type, Authorization, X-Requested-With\r\n");
            }
            grace_sb_push_str(sb, ka ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n");
            if (rt->blen > 0 && rt->body) grace_sb_push_mem(sb, rt->body, rt->blen);
            if (ka) {
                rt->baked_ka_len = (size_t)sb->len;
                rt->baked_ka = grace_sb_finish(sb);
            } else {
                rt->baked_close_len = (size_t)sb->len;
                rt->baked_close = grace_sb_finish(sb);
            }
            grace_sb_free(sb);
        }
    }
}

static void grace_worker_grow_slab(GraceHttpWorker *w) {
    uint32_t old_cap = w->slot_cap;
    uint32_t new_cap = old_cap ? ((old_cap < 2048u) ? (old_cap * 2u) : (old_cap + 2048u)) : 256u;
    GraceHttpSlot *ns = (GraceHttpSlot *)realloc(w->slots, (size_t)new_cap * sizeof(GraceHttpSlot));
    if (!ns) grace_trap("oom", "failed to grow HTTP connection slab");
    w->slots = ns;
    for (uint32_t i = old_cap; i < new_cap; i++) {
        memset(&w->slots[i], 0, sizeof(GraceHttpSlot));
        w->slots[i].fd = GRACE_INVALID_SOCK;
        w->slots[i].next_free = (i + 1u < new_cap) ? (i + 1u) : UINT32_MAX;
    }
    w->slots[new_cap - 1u].next_free = w->free_head;
    w->free_head = old_cap;
    w->slot_cap = new_cap;
}

static uint32_t grace_worker_alloc_slot(GraceHttpWorker *w) {
    if (w->free_head == UINT32_MAX) grace_worker_grow_slab(w);
    uint32_t idx = w->free_head;
    w->free_head = w->slots[idx].next_free;
    memset(&w->slots[idx], 0, sizeof(GraceHttpSlot));
    w->slots[idx].fd = GRACE_INVALID_SOCK;
    w->slots[idx].next_free = UINT32_MAX;
    return idx;
}

static void grace_worker_finish_close_slot(GraceHttpWorker *w, uint32_t idx) {
    GraceHttpSlot *sl = &w->slots[idx];
    if (sl->state == GRACE_SLOT_FREE) return;
    if (grace_sock_valid(sl->fd)) {
        if (!(sl->flags & GRACE_SF_URING_FAST)) grace_evloop_del(w->ev, (int64_t)sl->fd);
        grace_sock_close(sl->fd);
        sl->fd = GRACE_INVALID_SOCK;
    }
    if ((sl->flags & GRACE_SF_URING_FAST) && w->uring_fast_count > 0) w->uring_fast_count--;
    grace_iobuf_release(&w->pool, sl->rbuf, sl->rcap);
    if (!(sl->flags & GRACE_SF_STATIC_WRITE) && sl->tx.wbuf) {
        grace_iobuf_release(&w->pool, sl->tx.wbuf, sl->wcap);
    }
    sl->rbuf = NULL; sl->rcap = 0; sl->rlen = 0;
    sl->tx.wbuf = NULL; sl->wcap = 0; sl->wlen = 0; sl->woff = 0;
    sl->flags = 0;
    sl->state = GRACE_SLOT_FREE;
    sl->next_free = w->free_head;
    w->free_head = idx;
    if (w->open_conns > 0) w->open_conns--;
    atomic_fetch_sub(&w->srv->active_conns, 1);
}

static void grace_worker_close_slot(GraceHttpWorker *w, uint32_t idx) {
    GraceHttpSlot *sl = &w->slots[idx];
    if (sl->state == GRACE_SLOT_FREE || (sl->flags & GRACE_SF_CLOSING)) return;
#if defined(__linux__)
    if ((sl->flags & GRACE_SF_URING_FAST) && (sl->flags & (GRACE_SF_RECV_INFLIGHT | GRACE_SF_SEND_INFLIGHT))) {
        sl->flags |= GRACE_SF_CLOSING;
        if (sl->flags & GRACE_SF_RECV_INFLIGHT) grace_uring_submit_cancel(w->ev, GRACE_URING_UD_RECV_TAG | (uint64_t)idx);
        if (sl->flags & GRACE_SF_SEND_INFLIGHT) grace_uring_submit_cancel(w->ev, GRACE_URING_UD_SEND_TAG | (uint64_t)idx);
        if (grace_sock_valid(sl->fd)) grace_sock_shutdown(sl->fd);
        return;
    }
#endif
    grace_worker_finish_close_slot(w, idx);
}

#if defined(__linux__)
static inline void grace_worker_uring_arm_recv(GraceHttpWorker *w, uint32_t idx) {
    GraceHttpSlot *sl = &w->slots[idx];
    if (sl->state == GRACE_SLOT_FREE || (sl->flags & (GRACE_SF_CLOSING | GRACE_SF_RECV_INFLIGHT))) return;
    if (!sl->rbuf) {
        sl->rbuf = grace_iobuf_acquire(&w->pool, &sl->rcap);
        sl->rlen = 0;
    } else if (sl->rlen + 2048u > sl->rcap) {
        if (sl->rcap >= 16u * 1024u * 1024u + 65536u) {
            grace_worker_close_slot(w, idx);
            return;
        }
        uint32_t ncap = sl->rcap * 2u;
        char *nb = (char *)malloc(ncap + 1u);
        memcpy(nb, sl->rbuf, sl->rlen);
        grace_iobuf_release(&w->pool, sl->rbuf, sl->rcap);
        sl->rbuf = nb;
        sl->rcap = ncap;
    }
    if (grace_uring_submit_recv(w->ev, sl->fd, sl->rbuf + sl->rlen, sl->rcap - sl->rlen, idx)) {
        sl->flags |= GRACE_SF_RECV_INFLIGHT;
    } else {
        sl->flags &= (uint8_t)~GRACE_SF_URING_FAST;
        if (w->uring_fast_count > 0) w->uring_fast_count--;
        grace_evloop_add(w->ev, (int64_t)sl->fd, GRACE_NET_READABLE, (int64_t)(idx + 1u));
    }
}
#endif

/* Detached task for upgraded long-lived streams (WS / SSE) or pure-Grace TLS 1.3 + HTTP/2 */
typedef struct {
    GraceHttpServer *srv;
    GraceClosure *closure;
    GraceClosure *trampoline;
    GraceHttpReq *req;
    grace_sock_t fd;
    GraceBytes *initial_rx;
    char remote_ip[48];
    int is_tls;
} GraceHttpStreamTask;

static void grace_http_stream_task_exec(GraceHttpStreamTask *t) {
    GraceHttpServer *s = t->srv;
    if (t->is_tls) {
        if (s->tls_handler && s->tls_handler->fn) {
            GraceHttpClosure4Fn fn = (GraceHttpClosure4Fn)s->tls_handler->fn;
            fn(s->tls_handler->env, (int64_t)(uintptr_t)s, (int64_t)t->fd, (int64_t)(uintptr_t)t->remote_ip, s->tls_cfg_ptr);
        } else {
            grace_sock_close(t->fd);
        }
    } else {
        if (t->trampoline && t->trampoline->fn) {
            GraceHttpClosure4Fn fn = (GraceHttpClosure4Fn)t->trampoline->fn;
            fn(t->trampoline->env, (int64_t)(uintptr_t)t->closure, (int64_t)(uintptr_t)t->req, (int64_t)t->fd, (int64_t)(uintptr_t)t->initial_rx);
        } else {
            grace_sock_close(t->fd);
        }
        if (t->req) { grace_http_req_free(t->req); free(t->req); }
        if (t->initial_rx) grace_bytes_free(t->initial_rx);
    }
    atomic_fetch_sub(&s->active_conns, 1);
}

static void grace_http_stream_task_run(GraceHttpStreamTask *t) {
    grace_http_stream_task_exec(t);
    free(t);
}

static _Thread_local int64_t g_tls_stream_cache = 0;

int64_t grace_tls_cache_has(void) {
    return g_tls_stream_cache != 0 ? 1 : 0;
}

int64_t grace_tls_cache_take(void) {
    int64_t p = g_tls_stream_cache;
    g_tls_stream_cache = 0;
    return p;
}

int64_t grace_tls_cache_put(int64_t p) {
    if (p != 0 && g_tls_stream_cache == 0) {
        g_tls_stream_cache = p;
        return 1;
    }
    return 0;
}

#ifndef _WIN32
#define GRACE_STREAM_POOL_THREADS 8
#define GRACE_STREAM_QUEUE_CAP    128

typedef struct GraceStreamPool {
    pthread_mutex_t mu;
    pthread_cond_t  cv;
    GraceHttpStreamTask ring[GRACE_STREAM_QUEUE_CAP];
    int head;
    int tail;
    int count;
    int busy_workers;
    int shutdown;
    int n_started;
    pthread_t threads[GRACE_STREAM_POOL_THREADS];
} GraceStreamPool;

static void *grace_stream_pool_worker(void *arg) {
    GraceStreamPool *p = (GraceStreamPool *)arg;
    pthread_mutex_lock(&p->mu);
    for (;;) {
        while (p->count == 0 && !p->shutdown) {
            pthread_cond_wait(&p->cv, &p->mu);
        }
        if (p->count == 0 && p->shutdown) {
            pthread_mutex_unlock(&p->mu);
            return NULL;
        }
        GraceHttpStreamTask task = p->ring[p->head];
        p->head = (p->head + 1) % GRACE_STREAM_QUEUE_CAP;
        p->count--;
        p->busy_workers++;
        pthread_mutex_unlock(&p->mu);

        grace_http_stream_task_exec(&task);

        pthread_mutex_lock(&p->mu);
        p->busy_workers--;
    }
}

static GraceStreamPool *grace_stream_pool_start(void) {
    GraceStreamPool *p = (GraceStreamPool *)calloc(1, sizeof(GraceStreamPool));
    if (!p) return NULL;
    pthread_mutex_init(&p->mu, NULL);
    pthread_cond_init(&p->cv, NULL);
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 512u * 1024u);
    for (int i = 0; i < GRACE_STREAM_POOL_THREADS; i++) {
        if (pthread_create(&p->threads[i], &attr, grace_stream_pool_worker, p) == 0) {
            p->n_started++;
        } else {
            break;
        }
    }
    pthread_attr_destroy(&attr);
    return p;
}

static void grace_stream_pool_stop(GraceStreamPool *p) {
    if (!p) return;
    pthread_mutex_lock(&p->mu);
    p->shutdown = 1;
    pthread_cond_broadcast(&p->cv);
    pthread_mutex_unlock(&p->mu);
    for (int i = 0; i < p->n_started; i++) {
        pthread_join(p->threads[i], NULL);
    }
    pthread_cond_destroy(&p->cv);
    pthread_mutex_destroy(&p->mu);
    free(p);
}
#endif

#ifdef _WIN32
static DWORD WINAPI grace_http_stream_thread(LPVOID arg) {
    grace_http_stream_task_run((GraceHttpStreamTask *)arg);
    return 0;
}
#else
static void *grace_http_stream_thread(void *arg) {
    grace_http_stream_task_run((GraceHttpStreamTask *)arg);
    return NULL;
}
#endif

static void grace_http_spawn_stream_task_val(struct GraceStreamPool *local_pool, const GraceHttpStreamTask *tv) {
    GraceHttpServer *s = tv->srv;
    atomic_fetch_add(&s->active_conns, 1);
#ifndef _WIN32
    GraceStreamPool *p = local_pool ? local_pool : s->stream_pool;
    if (p && p->n_started > 0) {
        pthread_mutex_lock(&p->mu);
        if (!p->shutdown && (p->busy_workers + p->count) < p->n_started && p->count < GRACE_STREAM_QUEUE_CAP) {
            p->ring[p->tail] = *tv;
            p->tail = (p->tail + 1) % GRACE_STREAM_QUEUE_CAP;
            p->count++;
            pthread_cond_signal(&p->cv);
            pthread_mutex_unlock(&p->mu);
            return;
        }
        pthread_mutex_unlock(&p->mu);
    }
#else
    (void)local_pool;
#endif
    GraceHttpStreamTask *t = (GraceHttpStreamTask *)malloc(sizeof(GraceHttpStreamTask));
    *t = *tv;
#ifdef _WIN32
    HANDLE th = CreateThread(NULL, 0, grace_http_stream_thread, t, 0, NULL);
    if (th) CloseHandle(th);
    else grace_http_stream_task_run(t);
#else
    pthread_t th;
    if (pthread_create(&th, NULL, grace_http_stream_thread, t) == 0) {
        pthread_detach(th);
    } else {
        grace_http_stream_task_run(t);
    }
#endif
}

static void grace_http_spawn_stream_task(GraceHttpStreamTask *t) {
    GraceHttpStreamTask copy = *t;
    free(t);
    grace_http_spawn_stream_task_val(NULL, &copy);
}

/* Attempts immediate non-blocking write (or queues batched io_uring SEND); returns 1 if done, 0 if pending, -1 on error. */
static int grace_worker_send_bytes(GraceHttpWorker *w, uint32_t idx, const char *data, size_t len, int is_static_ref, int close_after) {
    GraceHttpSlot *sl = &w->slots[idx];
#if defined(__linux__)
    if ((sl->flags & GRACE_SF_URING_FAST) && !(sl->flags & GRACE_SF_SEND_INFLIGHT)) {
        if (close_after) sl->flags |= GRACE_SF_CLOSE_AFTER;
        else sl->flags &= (uint8_t)~GRACE_SF_CLOSE_AFTER;
        const char *tx_ptr = data;
        if (is_static_ref) {
            sl->flags |= GRACE_SF_STATIC_WRITE;
            sl->tx.static_wptr = data;
            sl->woff = 0;
            sl->wlen = (uint32_t)len;
            sl->wcap = 0;
        } else {
            sl->flags &= (uint8_t)~GRACE_SF_STATIC_WRITE;
            if (len <= GRACE_IO_BUF_SZ) {
                sl->tx.wbuf = grace_iobuf_acquire(&w->pool, &sl->wcap);
            } else {
                sl->tx.wbuf = (char *)malloc(len);
                sl->wcap = (uint32_t)len;
            }
            memcpy(sl->tx.wbuf, data, len);
            sl->woff = 0;
            sl->wlen = (uint32_t)len;
            tx_ptr = sl->tx.wbuf;
        }
        int arm_ka = (!close_after && sl->rlen == 0);
        if (grace_uring_submit_send(w->ev, sl->fd, tx_ptr, (uint32_t)len, idx, arm_ka)) {
            sl->flags |= GRACE_SF_SEND_INFLIGHT;
            sl->state = GRACE_SLOT_WRITE;
            if (arm_ka && !(sl->flags & GRACE_SF_RECV_INFLIGHT)) {
                grace_worker_uring_arm_recv(w, idx);
            }
            return 0;
        }
        if (!is_static_ref && sl->tx.wbuf) {
            grace_iobuf_release(&w->pool, sl->tx.wbuf, sl->wcap);
        }
        sl->tx.wbuf = NULL; sl->wcap = 0; sl->wlen = 0;
        sl->flags &= (uint8_t)~GRACE_SF_STATIC_WRITE;
    }
#endif
    size_t off = 0;
    while (off < len) {
#ifdef _WIN32
        int chunk = (len - off > 65536u) ? 65536 : (int)(len - off);
        int n = send(sl->fd, data + off, chunk, 0);
#else
        ssize_t n = send(sl->fd, data + off, len - off, GRACE_SEND_FLAGS);
#endif
        if (n > 0) {
            off += (size_t)n;
        } else {
#ifndef _WIN32
            if (n < 0 && errno == EINTR) continue;
#endif
            if (n < 0 && grace_sock_would_block()) {
                size_t rem = len - off;
                if (close_after) sl->flags |= GRACE_SF_CLOSE_AFTER;
                else sl->flags &= (uint8_t)~GRACE_SF_CLOSE_AFTER;
                if (is_static_ref) {
                    sl->flags |= GRACE_SF_STATIC_WRITE;
                    sl->tx.static_wptr = data;
                    sl->woff = (uint32_t)off;
                    sl->wlen = (uint32_t)len;
                    sl->wcap = 0;
                } else {
                    sl->flags &= (uint8_t)~GRACE_SF_STATIC_WRITE;
                    if (rem <= GRACE_IO_BUF_SZ) {
                        sl->tx.wbuf = grace_iobuf_acquire(&w->pool, &sl->wcap);
                    } else {
                        sl->tx.wbuf = (char *)malloc(rem);
                        sl->wcap = (uint32_t)rem;
                    }
                    memcpy(sl->tx.wbuf, data + off, rem);
                    sl->woff = 0;
                    sl->wlen = (uint32_t)rem;
                }
                sl->state = GRACE_SLOT_WRITE;
                grace_evloop_mod(w->ev, (int64_t)sl->fd, GRACE_NET_READABLE | GRACE_NET_WRITABLE, (int64_t)(idx + 1u));
                return 0;
            }
            return -1;
        }
    }
    if (close_after) return -1;
    return 1;
}

/* Zero-snprintf fast HTTP/1.1 response formatter into caller's stack buffer. Returns total bytes, or 0 if too large. */
static inline size_t grace_http_format_resp_fast(
    char *out, size_t cap, int64_t status, const char *ctype,
    const GraceHttpKV *extra_hdrs, size_t extra_n,
    const char *cors_origin, int keep_alive,
    const void *body, size_t blen, int head_only
) {
    size_t send_blen = (head_only || !body) ? 0 : blen;
    /* Ultra-fast common path: 200 OK, no CORS, no extra headers, body fits in stack buf */
    if (__builtin_expect(status == 200 && extra_n == 0 && (!cors_origin || !cors_origin[0]) && send_blen + 256 <= cap, 1)) {
        size_t pos = 0;
        if (ctype == GRACE_CTYPE_JSON || (ctype && strcmp(ctype, GRACE_CTYPE_JSON) == 0)) {
            static const char PFX_JSON[] = "HTTP/1.1 200 OK\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: ";
            memcpy(out, PFX_JSON, sizeof(PFX_JSON) - 1);
            pos = sizeof(PFX_JSON) - 1;
        } else {
            static const char PFX_200[] = "HTTP/1.1 200 OK\r\n";
            memcpy(out, PFX_200, sizeof(PFX_200) - 1);
            pos = sizeof(PFX_200) - 1;
            if (ctype && ctype[0]) {
                size_t cl = strlen(ctype);
                if (pos + cl + 128 + send_blen > cap) return 0;
                memcpy(out + pos, "Content-Type: ", 14); pos += 14;
                memcpy(out + pos, ctype, cl); pos += cl;
                out[pos++] = '\r'; out[pos++] = '\n';
            }
            memcpy(out + pos, "Content-Length: ", 16); pos += 16;
        }
        pos += grace_http_u64_to_dec(out + pos, (uint64_t)blen);
        if (keep_alive) {
            static const char SFX_KA[] = "\r\nX-Powered-By: Grace/0.2.16\r\nConnection: keep-alive\r\n\r\n";
            memcpy(out + pos, SFX_KA, sizeof(SFX_KA) - 1);
            pos += sizeof(SFX_KA) - 1;
        } else {
            static const char SFX_CL[] = "\r\nX-Powered-By: Grace/0.2.16\r\nConnection: close\r\n\r\n";
            memcpy(out + pos, SFX_CL, sizeof(SFX_CL) - 1);
            pos += sizeof(SFX_CL) - 1;
        }
        if (send_blen > 0) {
            memcpy(out + pos, body, send_blen);
            pos += send_blen;
        }
        return pos;
    }

    size_t ctype_len = (ctype && ctype[0]) ? strlen(ctype) : 0;
    size_t cors_len = (cors_origin && cors_origin[0]) ? strlen(cors_origin) : 0;
    if (send_blen + ctype_len + cors_len + 512 > cap || extra_n > 16) return 0;

    size_t pos = 0;
    memcpy(out + pos, "HTTP/1.1 ", 9); pos += 9;
    pos += grace_http_u64_to_dec(out + pos, (uint64_t)(status > 0 ? status : 200));
    out[pos++] = ' ';
    const char *st_txt = grace_http_status_text(status);
    size_t stl = strlen(st_txt);
    memcpy(out + pos, st_txt, stl); pos += stl;
    out[pos++] = '\r'; out[pos++] = '\n';

    if (ctype_len > 0) {
        memcpy(out + pos, "Content-Type: ", 14); pos += 14;
        memcpy(out + pos, ctype, ctype_len); pos += ctype_len;
        out[pos++] = '\r'; out[pos++] = '\n';
    }
    memcpy(out + pos, "Content-Length: ", 16); pos += 16;
    pos += grace_http_u64_to_dec(out + pos, (uint64_t)blen);
    static const char XPOW[] = "\r\nX-Powered-By: Grace/0.2.16\r\n";
    memcpy(out + pos, XPOW, sizeof(XPOW) - 1); pos += sizeof(XPOW) - 1;

    if (cors_len > 0) {
        memcpy(out + pos, "Access-Control-Allow-Origin: ", 29); pos += 29;
        memcpy(out + pos, cors_origin, cors_len); pos += cors_len;
        static const char CORS_TAIL[] = "\r\nAccess-Control-Allow-Methods: GET, POST, PUT, PATCH, DELETE, OPTIONS\r\n"
                                        "Access-Control-Allow-Headers: Content-Type, Authorization, X-Requested-With\r\n";
        memcpy(out + pos, CORS_TAIL, sizeof(CORS_TAIL) - 1); pos += sizeof(CORS_TAIL) - 1;
    }
    for (size_t i = 0; i < extra_n; i++) {
        size_t kl = strlen(extra_hdrs[i].k), vl = strlen(extra_hdrs[i].v);
        if (pos + kl + vl + 4 + send_blen + 32 >= cap) return 0;
        memcpy(out + pos, extra_hdrs[i].k, kl); pos += kl;
        out[pos++] = ':'; out[pos++] = ' ';
        memcpy(out + pos, extra_hdrs[i].v, vl); pos += vl;
        out[pos++] = '\r'; out[pos++] = '\n';
    }
    const char *conn_s = keep_alive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n";
    size_t cl = keep_alive ? 26 : 21;
    if (pos + cl + send_blen > cap) return 0;
    memcpy(out + pos, conn_s, cl); pos += cl;
    if (send_blen > 0) { memcpy(out + pos, body, send_blen); pos += send_blen; }
    return pos;
}

/* Zero-alloc HTTP/1.1 wire evaluator for pure-Grace TLS 1.3 connections.
 * Returns:
 *   0  = need more bytes in `rx`
 *   1  = served keep-alive (wire bytes placed in `out_wire`, request shifted off `rx`)
 *   2  = served Connection: close (wire bytes placed in `out_wire`, request shifted off `rx`)
 *  -1  = malformed / too large (close connection)
 *  -2  = matched a WS / SSE upgrade route (`rx` untouched; caller handles upgrade!)
 */
int64_t grace_http_eval_h1_wire(GraceHttpServer *s, GraceBytes *rx, const char *remote_ip, GraceBytes *out_wire) {
    if (!s || !rx || !out_wire) return -1;
    if (rx->len == 0) return 0;

    char *buf = (char *)rx->data;
    size_t rlen = (size_t)rx->len;
    char *hdr_end = grace_http_find_crlfcrlf(buf, rlen);
    if (!hdr_end) {
        return (rlen >= 65536u) ? -1 : 0;
    }

    size_t hdr_bytes = (size_t)(hdr_end - buf) + 4u;
    char *line_end = (char *)memchr(buf, '\n', hdr_bytes);
    if (__builtin_expect(!line_end || line_end == buf || line_end[-1] != '\r', 0)) return -1;
    line_end--;

    size_t line_len = (size_t)(line_end - buf);
    const char *sp1 = (const char *)memchr(buf, ' ', line_len);
    if (__builtin_expect(!sp1 || sp1 == buf, 0)) return -1;
    const char *mptr = buf;
    size_t mlen = (size_t)(sp1 - buf);
    const char *tptr = sp1 + 1;
    size_t rem_line = (size_t)(line_end - tptr);
    const char *sp2 = (const char *)memchr(tptr, ' ', rem_line);
    size_t tlen = sp2 ? (size_t)(sp2 - tptr) : rem_line;
    if (__builtin_expect(tlen == 0, 0)) return -1;

    int keep_alive = 1;
    if (sp2) {
        const char *vptr = sp2 + 1;
        size_t vlen = (size_t)(line_end - vptr);
        if (vlen >= 8 && vptr[7] == '0') keep_alive = 0;
    }

    size_t content_len = 0;
    const char *hdrs_start = line_end + 2;
    const char *hp = hdrs_start;
    const char *hlim = hdr_end + 2;
    while (hp < hdr_end) {
        const char *nl = (const char *)memchr(hp, '\n', (size_t)(hlim - hp));
        if (!nl || nl <= hp) break;
        if (hp[0] == 'C' || hp[0] == 'c') {
            const char *le = (nl[-1] == '\r') ? (nl - 1) : nl;
            const char *col = (const char *)memchr(hp, ':', (size_t)(le - hp));
            if (col) {
                size_t kl = (size_t)(col - hp);
                const char *vs = col + 1;
                while (vs < le && (*vs == ' ' || *vs == '\t')) vs++;
                const char *ve = le;
                while (ve > vs && (ve[-1] == ' ' || ve[-1] == '\t')) ve--;
                if (kl == 14 && grace_ascii_nieq(hp, "content-length", 14)) {
                    size_t cl = 0;
                    for (const char *p = vs; p < ve && *p >= '0' && *p <= '9'; p++) {
                        cl = cl * 10u + (size_t)(*p - '0');
                        if (cl > 16u * 1024u * 1024u + 1u) break;
                    }
                    content_len = cl;
                } else if (kl == 10 && grace_ascii_nieq(hp, "connection", 10)) {
                    size_t vl = (size_t)(ve - vs);
                    if (vl == 5 && grace_ascii_nieq(vs, "close", 5)) keep_alive = 0;
                    else if (vl == 10 && grace_ascii_nieq(vs, "keep-alive", 10)) keep_alive = 1;
                }
            }
        }
        hp = nl + 1;
    }

    if (__builtin_expect(content_len > 16u * 1024u * 1024u, 0)) return -1;
    size_t total_need = hdr_bytes + content_len;
    if (__builtin_expect(rlen < total_need, 0)) return 0;

    /* Fast path #1: pre-baked static GET route (zero malloc, single memcpy into out_wire!) */
    int is_get = (mlen == 3 && mptr[0] == 'G' && mptr[1] == 'E' && mptr[2] == 'T');
    if (is_get && content_len == 0 && !s->logger_enabled) {
        for (size_t i = 0; i < s->rlen; i++) {
            GraceHttpRoute *rt = &s->routes[i];
            if (rt->is_static_get && rt->baked_ka && rt->pattern_len == tlen && memcmp(rt->pattern, tptr, tlen) == 0) {
                const char *wire = keep_alive ? rt->baked_ka : rt->baked_close;
                size_t wlen = keep_alive ? rt->baked_ka_len : rt->baked_close_len;
                out_wire->len = 0;
                grace_bytes_reserve(out_wire, (int64_t)wlen);
                memcpy(out_wire->data, wire, wlen);
                out_wire->len = (int64_t)wlen;
                size_t rem = rlen - total_need;
                if (rem > 0) memmove(rx->data, rx->data + total_need, rem);
                rx->len = (int64_t)rem;
                return keep_alive ? 1 : 2;
            }
        }
    }

    size_t hdrs_len = (hdr_end > hdrs_start) ? (size_t)(hdr_end - hdrs_start) : 0;
    GraceHttpReq stack_req;
    grace_http_init_req_fast(&stack_req, mptr, mlen, tptr, tlen,
        hdrs_start, hdrs_len, buf + hdr_bytes, content_len, 0, (remote_ip && remote_ip[0]) ? remote_ip : "127.0.0.1");

    if (__builtin_expect(s->has_upgrades, 0)) {
        for (size_t i = 0; i < s->rlen; i++) {
            GraceHttpRoute *rt = &s->routes[i];
            if (rt->route_kind == GRACE_ROUTE_HTTP) continue;
            int method_ok = (rt->method_kind == 255u) ||
                            (rt->method_kind != 0 && rt->method_kind == stack_req.method_kind) ||
                            (rt->method_kind == 0 && strcmp(rt->method, stack_req.method) == 0);
            if (!method_ok) continue;
            if (grace_http_match_pattern(rt->pattern, stack_req.path, &stack_req)) {
                grace_http_req_free(&stack_req);
                return -2;
            }
        }
    }

    int head_only = 0;
    GraceHttpResp *resp = grace_http_dispatch_req(s, &stack_req, &head_only);
    grace_http_req_free(&stack_req);

    size_t rem = rlen - total_need;
    if (rem > 0) memmove(rx->data, rx->data + total_need, rem);
    rx->len = (int64_t)rem;

    size_t need_out = resp->body_len + 1024u;
    out_wire->len = 0;
    grace_bytes_reserve(out_wire, (int64_t)need_out);
    size_t fast_n = grace_http_format_resp_fast((char *)out_wire->data, (size_t)out_wire->cap,
        resp->status, resp->ctype, resp->headers, resp->hlen, s->cors_origin, keep_alive,
        resp->body, resp->body_len, head_only);
    if (__builtin_expect(fast_n > 0, 1)) {
        out_wire->len = (int64_t)fast_n;
    } else {
        size_t send_blen = (head_only || !resp->body) ? 0 : resp->body_len;
        GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)(send_blen + 512));
        grace_sb_push_str(sb, "HTTP/1.1 ");
        grace_sb_push_i64(sb, resp->status);
        grace_sb_push_byte(sb, ' ');
        grace_sb_push_str(sb, grace_http_status_text(resp->status));
        grace_sb_push_mem(sb, "\r\n", 2);
        if (resp->ctype && resp->ctype[0]) {
            grace_sb_push_str(sb, "Content-Type: ");
            grace_sb_push_str(sb, resp->ctype);
            grace_sb_push_mem(sb, "\r\n", 2);
        }
        grace_sb_push_str(sb, "Content-Length: ");
        grace_sb_push_i64(sb, (int64_t)resp->body_len);
        grace_sb_push_str(sb, "\r\nX-Powered-By: Grace/0.2.16\r\n");
        if (s->cors_origin && s->cors_origin[0]) {
            grace_sb_push_str(sb, "Access-Control-Allow-Origin: ");
            grace_sb_push_str(sb, s->cors_origin);
            grace_sb_push_str(sb, "\r\nAccess-Control-Allow-Methods: GET, POST, PUT, PATCH, DELETE, OPTIONS\r\n"
                                  "Access-Control-Allow-Headers: Content-Type, Authorization, X-Requested-With\r\n");
        }
        for (size_t i = 0; i < resp->hlen; i++) {
            grace_sb_push_str(sb, resp->headers[i].k);
            grace_sb_push_mem(sb, ": ", 2);
            grace_sb_push_str(sb, resp->headers[i].v);
            grace_sb_push_mem(sb, "\r\n", 2);
        }
        grace_sb_push_str(sb, keep_alive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n");
        if (send_blen > 0) grace_sb_push_mem(sb, resp->body, send_blen);
        out_wire->len = 0;
        grace_bytes_reserve(out_wire, sb->len);
        memcpy(out_wire->data, sb->data, (size_t)sb->len);
        out_wire->len = sb->len;
        grace_sb_free(sb);
    }
    grace_http_resp_free(resp);
    return keep_alive ? 1 : 2;
}

static int grace_worker_send_resp(
    GraceHttpWorker *w, uint32_t idx, int64_t status, const char *ctype,
    const GraceHttpKV *extra_hdrs, size_t extra_n,
    const char *cors_origin, int keep_alive,
    const void *body, size_t blen, int head_only
) {
#if defined(__linux__)
    GraceHttpSlot *sl = &w->slots[idx];
    if (__builtin_expect((sl->flags & GRACE_SF_URING_FAST) && !(sl->flags & GRACE_SF_SEND_INFLIGHT), 1)) {
        uint32_t wcap = 0;
        char *wb = (blen <= 256u && extra_n == 0 && (!cors_origin || !cors_origin[0]))
            ? grace_iobuf_acquire_small(&w->pool, &wcap)
            : grace_iobuf_acquire(&w->pool, &wcap);
        size_t fast_n = grace_http_format_resp_fast(wb, wcap, status, ctype,
            extra_hdrs, extra_n, cors_origin, keep_alive, body, blen, head_only);
        if (__builtin_expect(fast_n > 0, 1)) {
            sl->flags &= (uint8_t)~GRACE_SF_STATIC_WRITE;
            if (!keep_alive) sl->flags |= GRACE_SF_CLOSE_AFTER;
            else sl->flags &= (uint8_t)~GRACE_SF_CLOSE_AFTER;
            sl->tx.wbuf = wb; sl->wcap = wcap; sl->woff = 0; sl->wlen = (uint32_t)fast_n;
            int arm_ka = (keep_alive && sl->rlen == 0);
            if (grace_uring_submit_send(w->ev, sl->fd, wb, (uint32_t)fast_n, idx, arm_ka)) {
                sl->flags |= GRACE_SF_SEND_INFLIGHT;
                sl->state = GRACE_SLOT_WRITE;
                if (arm_ka && !(sl->flags & GRACE_SF_RECV_INFLIGHT)) {
                    grace_worker_uring_arm_recv(w, idx);
                }
                return 0;
            }
            sl->tx.wbuf = NULL; sl->wcap = 0; sl->wlen = 0;
        }
        grace_iobuf_release(&w->pool, wb, wcap);
    }
#endif
    char stack_out[8192];
    size_t fast_n = grace_http_format_resp_fast(stack_out, sizeof(stack_out), status, ctype,
        extra_hdrs, extra_n, cors_origin, keep_alive, body, blen, head_only);
    if (__builtin_expect(fast_n > 0, 1)) {
        return grace_worker_send_bytes(w, idx, stack_out, fast_n, 0, !keep_alive);
    }

    size_t send_blen = (head_only || !body) ? 0 : blen;
    GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)(send_blen + 512));
    grace_sb_push_str(sb, "HTTP/1.1 ");
    grace_sb_push_i64(sb, status);
    grace_sb_push_byte(sb, ' ');
    grace_sb_push_str(sb, grace_http_status_text(status));
    grace_sb_push_mem(sb, "\r\n", 2);
    if (ctype && ctype[0]) {
        grace_sb_push_str(sb, "Content-Type: ");
        grace_sb_push_str(sb, ctype);
        grace_sb_push_mem(sb, "\r\n", 2);
    }
    grace_sb_push_str(sb, "Content-Length: ");
    grace_sb_push_i64(sb, (int64_t)blen);
    grace_sb_push_str(sb, "\r\nX-Powered-By: Grace/0.2.16\r\n");
    if (cors_origin && cors_origin[0]) {
        grace_sb_push_str(sb, "Access-Control-Allow-Origin: ");
        grace_sb_push_str(sb, cors_origin);
        grace_sb_push_str(sb, "\r\nAccess-Control-Allow-Methods: GET, POST, PUT, PATCH, DELETE, OPTIONS\r\n"
                              "Access-Control-Allow-Headers: Content-Type, Authorization, X-Requested-With\r\n");
    }
    for (size_t i = 0; i < extra_n; i++) {
        grace_sb_push_str(sb, extra_hdrs[i].k);
        grace_sb_push_mem(sb, ": ", 2);
        grace_sb_push_str(sb, extra_hdrs[i].v);
        grace_sb_push_mem(sb, "\r\n", 2);
    }
    grace_sb_push_str(sb, keep_alive ? "Connection: keep-alive\r\n\r\n" : "Connection: close\r\n\r\n");
    if (send_blen > 0) grace_sb_push_mem(sb, body, send_blen);
    int rc = grace_worker_send_bytes(w, idx, sb->data, (size_t)sb->len, 0, !keep_alive);
    grace_sb_free(sb);
    return rc;
}

/* Processes as many complete HTTP/1.1 requests as are currently buffered in slot->rbuf. */
static void grace_worker_process_buf(GraceHttpWorker *w, uint32_t idx, uint32_t now_s) {
    GraceHttpServer *s = w->srv;
    GraceHttpSlot *sl = &w->slots[idx];

    while (sl->state != GRACE_SLOT_FREE && sl->state != GRACE_SLOT_WRITE && sl->rlen > 0) {
        char *buf = sl->rbuf;
        char *hdr_end = grace_http_find_crlfcrlf(buf, sl->rlen);
        if (!hdr_end) {
            if (sl->rlen >= 65536u) {
                if (grace_worker_send_resp(w, idx, 431, "text/plain", NULL, 0, s->cors_origin, 0, "Headers Too Large\n", 18, 0) != 0) {
                    grace_worker_close_slot(w, idx);
                }
            }
            return;
        }

        size_t hdr_bytes = (size_t)(hdr_end - buf) + 4u;
        char *line_end = (char *)memchr(buf, '\n', hdr_bytes);
        if (__builtin_expect(!line_end || line_end == buf || line_end[-1] != '\r', 0)) {
            if (grace_worker_send_resp(w, idx, 400, "text/plain", NULL, 0, s->cors_origin, 0, "Bad Request\n", 12, 0) != 0) {
                grace_worker_close_slot(w, idx);
            }
            return;
        }
        line_end--; /* point at '\r' */

        /* Zero-copy, zero-sscanf request line parse: METHOD SP TARGET SP VERSION */
        size_t line_len = (size_t)(line_end - buf);
        const char *sp1 = (const char *)memchr(buf, ' ', line_len);
        if (__builtin_expect(!sp1 || sp1 == buf, 0)) {
            if (grace_worker_send_resp(w, idx, 400, "text/plain", NULL, 0, s->cors_origin, 0, "Bad Request\n", 12, 0) != 0) {
                grace_worker_close_slot(w, idx);
            }
            return;
        }
        const char *mptr = buf;
        size_t mlen = (size_t)(sp1 - buf);
        const char *tptr = sp1 + 1;
        size_t rem_line = (size_t)(line_end - tptr);
        const char *sp2 = (const char *)memchr(tptr, ' ', rem_line);
        size_t tlen = sp2 ? (size_t)(sp2 - tptr) : rem_line;
        if (__builtin_expect(tlen == 0, 0)) {
            if (grace_worker_send_resp(w, idx, 400, "text/plain", NULL, 0, s->cors_origin, 0, "Bad Request\n", 12, 0) != 0) {
                grace_worker_close_slot(w, idx);
            }
            return;
        }
        int keep_alive = 1;
        if (sp2) {
            const char *vptr = sp2 + 1;
            size_t vlen = (size_t)(line_end - vptr);
            if (vlen >= 8 && vptr[7] == '0') keep_alive = 0;
        }

        /* Fast pre-scan: only inspect header lines starting with 'C'/'c' (Content-Length / Connection) */
        size_t content_len = 0;
        const char *hdrs_start = line_end + 2;
        const char *hp = hdrs_start;
        const char *hlim = hdr_end + 2;
        while (hp < hdr_end) {
            const char *nl = (const char *)memchr(hp, '\n', (size_t)(hlim - hp));
            if (!nl || nl <= hp) break;
            if (hp[0] == 'C' || hp[0] == 'c') {
                const char *le = (nl[-1] == '\r') ? (nl - 1) : nl;
                const char *col = (const char *)memchr(hp, ':', (size_t)(le - hp));
                if (col) {
                    size_t kl = (size_t)(col - hp);
                    const char *vs = col + 1;
                    while (vs < le && (*vs == ' ' || *vs == '\t')) vs++;
                    const char *ve = le;
                    while (ve > vs && (ve[-1] == ' ' || ve[-1] == '\t')) ve--;
                    if (kl == 14 && grace_ascii_nieq(hp, "content-length", 14)) {
                        size_t cl = 0;
                        for (const char *p = vs; p < ve && *p >= '0' && *p <= '9'; p++) {
                            cl = cl * 10u + (size_t)(*p - '0');
                            if (cl > 16u * 1024u * 1024u + 1u) break;
                        }
                        content_len = cl;
                    } else if (kl == 10 && grace_ascii_nieq(hp, "connection", 10)) {
                        size_t vl = (size_t)(ve - vs);
                        if (vl == 5 && grace_ascii_nieq(vs, "close", 5)) keep_alive = 0;
                        else if (vl == 10 && grace_ascii_nieq(vs, "keep-alive", 10)) keep_alive = 1;
                    }
                }
            }
            hp = nl + 1;
        }

        if (__builtin_expect(content_len > 16u * 1024u * 1024u, 0)) {
            if (grace_worker_send_resp(w, idx, 413, "text/plain", NULL, 0, s->cors_origin, 0, "Payload Too Large\n", 18, 0) != 0) {
                grace_worker_close_slot(w, idx);
            }
            return;
        }

        size_t total_need = hdr_bytes + content_len;
        if (__builtin_expect(sl->rlen < total_need, 0)) {
            if (total_need > sl->rcap) {
                uint32_t ncap = (uint32_t)(total_need + 1024u);
                char *nb = (char *)malloc(ncap + 1u);
                memcpy(nb, sl->rbuf, sl->rlen);
                nb[sl->rlen] = '\0';
                grace_iobuf_release(&w->pool, sl->rbuf, sl->rcap);
                sl->rbuf = nb;
                sl->rcap = ncap;
            }
            return; /* wait for remaining body bytes asynchronously! */
        }

        sl->last_active_s = now_s;

        /* ULTRA-FAST PATH #1: Pre-baked exact static GET route (zero malloc, zero copy, 1 send syscall!) */
        int is_get = (mlen == 3 && mptr[0] == 'G' && mptr[1] == 'E' && mptr[2] == 'T');
        if (is_get && content_len == 0 && !s->logger_enabled) {
            int served_static = 0;
            for (size_t i = 0; i < s->rlen; i++) {
                GraceHttpRoute *rt = &s->routes[i];
                if (rt->is_static_get && rt->baked_ka && rt->pattern_len == tlen && memcmp(rt->pattern, tptr, tlen) == 0) {
                    size_t rem = sl->rlen - total_need;
                    if (rem > 0) memmove(sl->rbuf, sl->rbuf + total_need, rem);
                    sl->rlen = (uint32_t)rem;
                    const char *wire = keep_alive ? rt->baked_ka : rt->baked_close;
                    size_t wlen = keep_alive ? rt->baked_ka_len : rt->baked_close_len;
                    int wrc = grace_worker_send_bytes(w, idx, wire, wlen, 1, !keep_alive);
                    if (wrc < 0) { grace_worker_close_slot(w, idx); return; }
                    if (wrc == 0) return;
                    served_static = 1;
                    break;
                }
            }
            if (served_static) {
                if (sl->rlen == 0) return;
                continue;
            }
        }

        /* ULTRA-FAST PATH #2: Stack-allocated zero-malloc dynamic HTTP route! */
        size_t hdrs_len = (hdr_end > hdrs_start) ? (size_t)(hdr_end - hdrs_start) : 0;
        GraceHttpReq stack_req;
        grace_http_init_req_fast(&stack_req, mptr, mlen, tptr, tlen,
            hdrs_start, hdrs_len, buf + hdr_bytes, content_len, sl->remote_ipv4, NULL);

        /* Check WebSocket / SSE upgrade routes only if server registered any */
        if (__builtin_expect(s->has_upgrades, 0)) {
            int upgraded = 0;
            for (size_t i = 0; i < s->rlen; i++) {
                GraceHttpRoute *rt = &s->routes[i];
                if (rt->route_kind == GRACE_ROUTE_HTTP) continue;
                int method_ok = (strcmp(rt->method, "*") == 0) || (strcmp(rt->method, stack_req.method) == 0);
                if (!method_ok) continue;
                if (grace_http_match_pattern(rt->pattern, stack_req.path, &stack_req)) {
                    /* Clone req to heap for detached streaming WS/SSE worker */
                    GraceHttpReq *hreq = (GraceHttpReq *)calloc(1, sizeof(GraceHttpReq));
                    char rip[48];
                    struct in_addr ina; ina.s_addr = sl->remote_ipv4;
                    if (!inet_ntop(AF_INET, &ina, rip, sizeof(rip))) strcpy(rip, "127.0.0.1");
                    char *tdup = grace_http_dup_n(tptr, tlen);
                    grace_http_init_req_target(hreq, stack_req.method, tdup, rip);
                    free(tdup);
                    if (hdrs_len > 0) {
                        char *hdup = grace_http_dup_n(hdrs_start, hdrs_len);
                        grace_http_parse_headers_text(hdup, hreq);
                        free(hdup);
                    }
                    for (size_t pi = 0; pi < stack_req.inline_plen; pi++) {
                        char *pk = grace_http_dup_n(stack_req.inline_params[pi].k, stack_req.inline_params[pi].klen);
                        char *pv = grace_url_decode_inner(stack_req.inline_params[pi].v, stack_req.inline_params[pi].vlen, 0);
                        grace_http_kv_push(&hreq->params, &hreq->plen, &hreq->pcap, pk, pv);
                        free(pk); free(pv);
                    }
                    if (content_len > 0) {
                        hreq->body = grace_http_dup_n(buf + hdr_bytes, content_len);
                        hreq->body_len = content_len;
                        hreq->own_flags |= GRACE_REQ_OWN_BODY;
                    } else {
                        hreq->body = (char *)""; hreq->body_len = 0;
                    }
                    grace_http_req_free(&stack_req);

                    grace_sock_t ufd = sl->fd;
                    if (!(sl->flags & GRACE_SF_URING_FAST)) grace_evloop_del(w->ev, (int64_t)ufd);
                    grace_sock_set_nonblocking_raw(ufd, 0);
                    grace_sock_set_nodelay_raw(ufd, 1);

                    size_t leftover = sl->rlen - total_need;
                    GraceBytes *init_rx = grace_bytes_with_capacity((int64_t)(leftover + 16));
                    if (leftover > 0) {
                        memcpy(init_rx->data, sl->rbuf + total_need, leftover);
                        init_rx->len = (int64_t)leftover;
                    }

                    sl->fd = GRACE_INVALID_SOCK;
                    grace_worker_close_slot(w, idx);

                    GraceHttpStreamTask *task = (GraceHttpStreamTask *)calloc(1, sizeof(GraceHttpStreamTask));
                    task->srv = s;
                    task->closure = rt->closure;
                    task->trampoline = rt->trampoline;
                    task->req = hreq;
                    task->fd = ufd;
                    task->initial_rx = init_rx;
                    task->is_tls = 0;
                    grace_http_spawn_stream_task(task);
                    upgraded = 1;
                    break;
                }
            }
            if (upgraded) return;
        }

        int head_only = 0;
        GraceHttpResp *resp = grace_http_dispatch_req(s, &stack_req, &head_only);
        grace_http_req_free(&stack_req);

        /* Shift remaining pipelined bytes AFTER stack_req (which borrowed raw_hdrs from rbuf!) is done */
        size_t rem = sl->rlen - total_need;
        if (rem > 0) {
            memmove(sl->rbuf, sl->rbuf + total_need, rem);
            sl->rbuf[rem] = '\0';
        }
        sl->rlen = (uint32_t)rem;

        int wrc = grace_worker_send_resp(w, idx, resp->status, resp->ctype,
            resp->headers, resp->hlen, s->cors_origin, keep_alive,
            resp->body, resp->body_len, head_only);
        grace_http_resp_free(resp);

        if (wrc < 0) { grace_worker_close_slot(w, idx); return; }
        if (wrc == 0) return; /* partial write armed in event loop */
    }
}

static void grace_worker_handle_read(GraceHttpWorker *w, uint32_t idx, uint32_t now_s) {
    GraceHttpSlot *sl = &w->slots[idx];
    if (sl->state == GRACE_SLOT_FREE || sl->state == GRACE_SLOT_WRITE) return;

    for (;;) {
        if (!sl->rbuf) {
            sl->rbuf = grace_iobuf_acquire(&w->pool, &sl->rcap);
            sl->rlen = 0;
        } else if (sl->rlen + 2048u > sl->rcap) {
            if (sl->rcap >= 16u * 1024u * 1024u + 65536u) {
                grace_worker_close_slot(w, idx);
                return;
            }
            uint32_t ncap = sl->rcap * 2u;
            char *nb = (char *)malloc(ncap + 1u);
            memcpy(nb, sl->rbuf, sl->rlen);
            grace_iobuf_release(&w->pool, sl->rbuf, sl->rcap);
            sl->rbuf = nb;
            sl->rcap = ncap;
        }
        size_t avail = (size_t)(sl->rcap - sl->rlen);
#ifdef _WIN32
        int n = recv(sl->fd, sl->rbuf + sl->rlen, avail > 65536u ? 65536 : (int)avail, 0);
#else
        ssize_t n = recv(sl->fd, sl->rbuf + sl->rlen, avail, 0);
#endif
        if (n > 0) {
            sl->rlen += (uint32_t)n;
            sl->rbuf[sl->rlen] = '\0';
            sl->state = GRACE_SLOT_READ;
            sl->last_active_s = now_s;
#if defined(__linux__)
            /* Promote active keep-alive connections (capped at 64/worker so idle conns use 0 buffers!)
             * into zero-syscall io_uring SEND+RECV mode on first received bytes. */
            if (w->ev->backend_kind == 1 && !(sl->flags & GRACE_SF_URING_FAST) && w->uring_fast_count < GRACE_URING_FAST_MAX) {
                grace_evloop_del(w->ev, (int64_t)sl->fd);
                sl->flags |= GRACE_SF_URING_FAST;
                w->uring_fast_count++;
            }
#endif
            grace_worker_process_buf(w, idx, now_s);
            if (sl->state == GRACE_SLOT_FREE || (sl->flags & GRACE_SF_CLOSING) || sl->state == GRACE_SLOT_WRITE) return;
#if defined(__linux__)
            if (sl->flags & GRACE_SF_URING_FAST) {
                if (!(sl->flags & GRACE_SF_RECV_INFLIGHT)) grace_worker_uring_arm_recv(w, idx);
                return;
            }
#endif
            /* Short read drained kernel receive buffer: avoid wasted second recv()->EAGAIN syscall! */
            if ((size_t)n < avail) {
                if (sl->rlen == 0) {
                    grace_iobuf_release(&w->pool, sl->rbuf, sl->rcap);
                    sl->rbuf = NULL; sl->rcap = 0;
                    sl->state = GRACE_SLOT_IDLE;
                }
                return;
            }
        } else if (n == 0) {
            grace_worker_close_slot(w, idx);
            return;
        } else {
#ifndef _WIN32
            if (errno == EINTR) continue;
#endif
            if (grace_sock_would_block()) {
                if (sl->rlen == 0) {
                    grace_iobuf_release(&w->pool, sl->rbuf, sl->rcap);
                    sl->rbuf = NULL; sl->rcap = 0;
                    sl->state = GRACE_SLOT_IDLE;
                }
                return;
            }
            grace_worker_close_slot(w, idx);
            return;
        }
    }
}

static void grace_worker_handle_write(GraceHttpWorker *w, uint32_t idx, uint32_t now_s) {
    GraceHttpSlot *sl = &w->slots[idx];
    if (sl->state != GRACE_SLOT_WRITE) return;

    const char *src = (sl->flags & GRACE_SF_STATIC_WRITE) ? sl->tx.static_wptr : sl->tx.wbuf;
    uint32_t total = sl->wlen;

    while (sl->woff < total) {
        size_t rem = (size_t)(total - sl->woff);
#ifdef _WIN32
        int n = send(sl->fd, src + sl->woff, rem > 65536u ? 65536 : (int)rem, 0);
#else
        ssize_t n = send(sl->fd, src + sl->woff, rem, GRACE_SEND_FLAGS);
#endif
        if (n > 0) {
            sl->woff += (uint32_t)n;
            sl->last_active_s = now_s;
        } else {
#ifndef _WIN32
            if (n < 0 && errno == EINTR) continue;
#endif
            if (n < 0 && grace_sock_would_block()) return;
            grace_worker_close_slot(w, idx);
            return;
        }
    }

    /* Write completely drained! Release write buffer immediately */
    if (!(sl->flags & GRACE_SF_STATIC_WRITE) && sl->tx.wbuf) {
        grace_iobuf_release(&w->pool, sl->tx.wbuf, sl->wcap);
    }
    sl->tx.wbuf = NULL; sl->wcap = 0; sl->wlen = 0; sl->woff = 0;
    sl->flags &= (uint8_t)~GRACE_SF_STATIC_WRITE;

    if (sl->flags & GRACE_SF_CLOSE_AFTER) {
        grace_worker_close_slot(w, idx);
        return;
    }

    sl->state = (sl->rlen > 0) ? GRACE_SLOT_READ : GRACE_SLOT_IDLE;
    grace_evloop_mod(w->ev, (int64_t)sl->fd, GRACE_NET_READABLE, (int64_t)(idx + 1u));
    if (sl->rlen > 0) {
        grace_worker_process_buf(w, idx, now_s);
        if (sl->state != GRACE_SLOT_FREE && sl->state != GRACE_SLOT_WRITE && sl->rlen == 0) {
            grace_iobuf_release(&w->pool, sl->rbuf, sl->rcap);
            sl->rbuf = NULL; sl->rcap = 0;
            sl->state = GRACE_SLOT_IDLE;
        }
    }
}

static void grace_worker_accept_all(GraceHttpWorker *w, uint32_t now_s) {
    GraceHttpServer *s = w->srv;
    for (;;) {
        struct sockaddr_in caddr;
        socklen_t clen = (socklen_t)sizeof(caddr);
        grace_sock_t cfd = accept(w->listen_fd, (struct sockaddr *)&caddr, &clen);
        if (!grace_sock_valid(cfd)) {
#ifndef _WIN32
            if (errno == EINTR) continue;
#endif
            break;
        }
        grace_sock_set_nodelay_raw(cfd, 1);

        /* Pure-Grace TLS 1.3 + ALPN h2 / http/1.1 mode */
        if (s->tls_handler && s->tls_handler->fn) {
#ifndef __linux__
            grace_sock_set_nonblocking_raw(cfd, 0);
#endif
            struct timeval tv; tv.tv_sec = 30; tv.tv_usec = 0;
            setsockopt(cfd, SOL_SOCKET, SO_RCVTIMEO, (const char *)&tv, (int)sizeof(tv));
            GraceHttpStreamTask task;
            memset(&task, 0, sizeof(task));
            task.srv = s;
            task.fd = cfd;
            task.is_tls = 1;
            if (!inet_ntop(AF_INET, &caddr.sin_addr, task.remote_ip, sizeof(task.remote_ip))) {
                strcpy(task.remote_ip, "127.0.0.1");
            }
            grace_http_spawn_stream_task_val(w->stream_pool, &task);
            continue;
        }

        /* Non-blocking async slab connection (zero heap buffer while idle!) */
        grace_sock_set_nonblocking_raw(cfd, 1);
        uint32_t idx = grace_worker_alloc_slot(w);
        GraceHttpSlot *sl = &w->slots[idx];
        sl->fd = cfd;
        sl->state = GRACE_SLOT_IDLE;
        sl->remote_ipv4 = caddr.sin_addr.s_addr;
        sl->last_active_s = now_s;
        w->open_conns++;
        atomic_fetch_add(&s->active_conns, 1);
        if (!grace_evloop_add(w->ev, (int64_t)cfd, GRACE_NET_READABLE, (int64_t)(idx + 1u))) {
            grace_worker_close_slot(w, idx);
        }
    }
}

#if defined(__linux__)
static void grace_worker_handle_uring_send(GraceHttpWorker *w, uint32_t idx, int32_t res, uint32_t now_s) {
    GraceHttpSlot *sl = &w->slots[idx];
    sl->flags &= (uint8_t)~GRACE_SF_SEND_INFLIGHT;
    if (sl->flags & GRACE_SF_CLOSING) {
        if (!(sl->flags & GRACE_SF_RECV_INFLIGHT)) grace_worker_finish_close_slot(w, idx);
        return;
    }
    if (res <= 0) {
        grace_worker_close_slot(w, idx);
        return;
    }
    const char *src = (sl->flags & GRACE_SF_STATIC_WRITE) ? sl->tx.static_wptr : sl->tx.wbuf;
    sl->woff += (uint32_t)res;
    if (__builtin_expect(sl->woff < sl->wlen, 0)) {
        if (grace_uring_submit_send(w->ev, sl->fd, src + sl->woff, sl->wlen - sl->woff, idx, 0)) {
            sl->flags |= GRACE_SF_SEND_INFLIGHT;
            return;
        }
        grace_worker_close_slot(w, idx);
        return;
    }
    if (!(sl->flags & GRACE_SF_STATIC_WRITE) && sl->tx.wbuf) {
        grace_iobuf_release(&w->pool, sl->tx.wbuf, sl->wcap);
    }
    sl->tx.wbuf = NULL; sl->wcap = 0; sl->wlen = 0; sl->woff = 0;
    sl->flags &= (uint8_t)~GRACE_SF_STATIC_WRITE;
    if (sl->flags & GRACE_SF_CLOSE_AFTER) {
        grace_worker_close_slot(w, idx);
        return;
    }
    sl->state = (sl->rlen > 0) ? GRACE_SLOT_READ : GRACE_SLOT_IDLE;
    if (sl->rlen > 0) {
        grace_worker_process_buf(w, idx, now_s);
        if (sl->state != GRACE_SLOT_FREE && !(sl->flags & (GRACE_SF_CLOSING | GRACE_SF_SEND_INFLIGHT | GRACE_SF_RECV_INFLIGHT)) && (sl->flags & GRACE_SF_URING_FAST)) {
            grace_worker_uring_arm_recv(w, idx);
        }
    } else if (!(sl->flags & GRACE_SF_RECV_INFLIGHT) && (sl->flags & GRACE_SF_URING_FAST)) {
        grace_worker_uring_arm_recv(w, idx);
    }
}

static void grace_worker_handle_uring_recv(GraceHttpWorker *w, uint32_t idx, int32_t res, uint32_t now_s) {
    GraceHttpSlot *sl = &w->slots[idx];
    sl->flags &= (uint8_t)~GRACE_SF_RECV_INFLIGHT;
    if (sl->flags & GRACE_SF_CLOSING) {
        if (!(sl->flags & GRACE_SF_SEND_INFLIGHT)) grace_worker_finish_close_slot(w, idx);
        return;
    }
    if (__builtin_expect(res > 0, 1)) {
        sl->rlen += (uint32_t)res;
        sl->rbuf[sl->rlen] = '\0';
        sl->last_active_s = now_s;
        if (!(sl->flags & GRACE_SF_SEND_INFLIGHT)) {
            sl->state = GRACE_SLOT_READ;
            grace_worker_process_buf(w, idx, now_s);
            if (sl->state != GRACE_SLOT_FREE && !(sl->flags & (GRACE_SF_CLOSING | GRACE_SF_SEND_INFLIGHT | GRACE_SF_RECV_INFLIGHT)) && (sl->flags & GRACE_SF_URING_FAST)) {
                grace_worker_uring_arm_recv(w, idx);
            }
        }
    } else if (res == -EINTR || res == -EAGAIN) {
        grace_worker_uring_arm_recv(w, idx);
    } else {
        grace_worker_close_slot(w, idx);
    }
}
#endif

#if defined(__linux__)
#define GRACE_TLS_DIRECT_PEERS 15

static void *grace_tls_direct_accept_thread(void *arg) {
    GraceHttpWorker *w = (GraceHttpWorker *)arg;
    GraceHttpServer *s = w->srv;
    GraceHttpClosure4Fn fn = (GraceHttpClosure4Fn)s->tls_handler->fn;
    void *env = s->tls_handler->env;
    int64_t cfg_ptr = s->tls_cfg_ptr;
    uint32_t loop_ip = htonl(INADDR_LOOPBACK);

    while (!atomic_load_explicit(&s->stop_flag, memory_order_relaxed)) {
        struct sockaddr_in caddr;
        socklen_t clen = (socklen_t)sizeof(caddr);
        grace_sock_t cfd = accept(w->listen_fd, (struct sockaddr *)&caddr, &clen);
        if (!grace_sock_valid(cfd)) {
            if (atomic_load_explicit(&s->stop_flag, memory_order_relaxed)) break;
            if (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK || errno == ECONNABORTED) continue;
            break;
        }
        const char *rip = "127.0.0.1";
        char rip_buf[48];
        if (__builtin_expect(caddr.sin_addr.s_addr != loop_ip, 0)) {
            if (inet_ntop(AF_INET, &caddr.sin_addr, rip_buf, sizeof(rip_buf))) rip = rip_buf;
        }
        atomic_fetch_add_explicit(&s->active_conns, 1, memory_order_relaxed);
        int busy = atomic_fetch_add_explicit(&w->tls_busy, 1, memory_order_relaxed) + 1;
        if (__builtin_expect(busy >= w->tls_threads, 0)) {
            /* All peer acceptors busy with long-lived keep-alive/WSS/SSE: hand off to detached thread */
            atomic_fetch_sub_explicit(&w->tls_busy, 1, memory_order_relaxed);
            GraceHttpStreamTask *ot = (GraceHttpStreamTask *)calloc(1, sizeof(GraceHttpStreamTask));
            ot->srv = s;
            ot->fd = cfd;
            ot->is_tls = 1;
            strcpy(ot->remote_ip, rip);
            pthread_t oth;
            if (pthread_create(&oth, NULL, grace_http_stream_thread, ot) == 0) {
                pthread_detach(oth);
            } else {
                grace_http_stream_task_run(ot);
            }
            continue;
        }
        fn(env, (int64_t)(uintptr_t)s, (int64_t)cfd, (int64_t)(uintptr_t)rip, cfg_ptr);
        atomic_fetch_sub_explicit(&w->tls_busy, 1, memory_order_relaxed);
        atomic_fetch_sub_explicit(&s->active_conns, 1, memory_order_relaxed);
    }
    return NULL;
}

static void grace_worker_tls_direct_loop(GraceHttpWorker *w) {
    GraceHttpServer *s = w->srv;
    /* Linux TCP inherits both TCP_NODELAY and SO_RCVTIMEO from listen_fd onto every accepted socket! */
    grace_sock_set_nodelay_raw(w->listen_fd, 1);
    struct timeval tv; tv.tv_sec = 30; tv.tv_usec = 0;
    setsockopt(w->listen_fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));

    pthread_t peers[GRACE_TLS_DIRECT_PEERS];
    int started = 0;
    w->tls_threads = 1 + GRACE_TLS_DIRECT_PEERS;
    atomic_store(&w->tls_busy, 0);

    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 512u * 1024u);
    for (int i = 0; i < GRACE_TLS_DIRECT_PEERS; i++) {
        if (pthread_create(&peers[i], &attr, grace_tls_direct_accept_thread, w) == 0) {
            started++;
        } else {
            break;
        }
    }
    pthread_attr_destroy(&attr);
    w->tls_threads = 1 + started;

    /* Run one direct-accept loop on this worker thread too */
    grace_tls_direct_accept_thread(w);

    for (int i = 0; i < started; i++) {
        pthread_join(peers[i], NULL);
    }
    if (grace_sock_valid(w->listen_fd)) {
        grace_sock_close(w->listen_fd);
        w->listen_fd = GRACE_INVALID_SOCK;
    }
}
#endif

static void grace_worker_loop(GraceHttpWorker *w) {
    GraceHttpServer *s = w->srv;
#if defined(__linux__)
    if (s->tls_handler && s->tls_handler->fn) {
        grace_worker_tls_direct_loop(w);
        return;
    }
    grace_evloop_uring_enable(w->ev);
#endif
    grace_sock_set_nonblocking_raw(w->listen_fd, 1);
    grace_evloop_add(w->ev, (int64_t)w->listen_fd, GRACE_NET_READABLE, 0);

    int64_t tokens[256];
    int64_t events[256];
    int32_t results[256];
    uint32_t now_s = grace_http_now_sec();
    uint32_t last_sweep = now_s;
    uint32_t poll_tick = 0;

    while (!atomic_load(&s->stop_flag)) {
        int64_t n = grace_evloop_poll_http(w->ev, tokens, events, results, 256, 250);
        if (atomic_load(&s->stop_flag)) break;
        if (n == 0 || (++poll_tick & 63u) == 0) {
            now_s = grace_http_now_sec();
        }

#if defined(__linux__)
        /* Pass 1: drain io_uring SEND completions first so send_inflight clears before any paired RECV in the same batch */
        for (int64_t i = 0; i < n; i++) {
            if (events[i] == GRACE_NET_URING_SEND) {
                uint32_t idx = (uint32_t)(tokens[i] - 1);
                if (idx < w->slot_cap && w->slots[idx].state != GRACE_SLOT_FREE) {
                    grace_worker_handle_uring_send(w, idx, results[i], now_s);
                }
            }
        }
#endif

        for (int64_t i = 0; i < n; i++) {
            int64_t ev = events[i];
            if (ev == GRACE_NET_URING_SEND) continue;
            int64_t tok = tokens[i];
            if (tok == 0) {
                grace_worker_accept_all(w, now_s);
            } else if (tok > 0) {
                uint32_t idx = (uint32_t)(tok - 1);
                if (idx >= w->slot_cap || w->slots[idx].state == GRACE_SLOT_FREE) continue;
#if defined(__linux__)
                if (ev == GRACE_NET_URING_RECV) {
                    grace_worker_handle_uring_recv(w, idx, results[i], now_s);
                    continue;
                }
#endif
                if (ev & GRACE_NET_ERROR) {
                    grace_worker_close_slot(w, idx);
                    continue;
                }
                if ((ev & GRACE_NET_WRITABLE) && w->slots[idx].state == GRACE_SLOT_WRITE) {
                    grace_worker_handle_write(w, idx, now_s);
                    if (w->slots[idx].state == GRACE_SLOT_FREE) continue;
                }
                if (ev & (GRACE_NET_READABLE | GRACE_NET_HUP)) {
                    grace_worker_handle_read(w, idx, now_s);
                }
            }
        }

        /* Reap stale keep-alive connections every 5 seconds (60s idle timeout) */
        if (now_s - last_sweep >= 5u) {
            last_sweep = now_s;
            for (uint32_t i = 0; i < w->slot_cap; i++) {
                if (w->slots[i].state != GRACE_SLOT_FREE && !(w->slots[i].flags & GRACE_SF_CLOSING) && (now_s - w->slots[i].last_active_s) > 60u) {
                    grace_worker_close_slot(w, i);
                }
            }
        }
    }

    /* Cleanly cancel any in-flight io_uring SEND/RECV ops & close all open slots */
    for (uint32_t i = 0; i < w->slot_cap; i++) {
        if (w->slots[i].state != GRACE_SLOT_FREE) grace_worker_close_slot(w, i);
    }
#if defined(__linux__)
    for (int tries = 0; tries < 20 && w->uring_fast_count > 0; tries++) {
        int64_t cn = grace_evloop_poll_http(w->ev, tokens, events, results, 256, 5);
        for (int64_t i = 0; i < cn; i++) {
            uint32_t idx = (uint32_t)(tokens[i] - 1);
            if (idx >= w->slot_cap || w->slots[idx].state == GRACE_SLOT_FREE) continue;
            if (events[i] == GRACE_NET_URING_SEND) grace_worker_handle_uring_send(w, idx, results[i], now_s);
            else if (events[i] == GRACE_NET_URING_RECV) grace_worker_handle_uring_recv(w, idx, results[i], now_s);
        }
    }
    for (uint32_t i = 0; i < w->slot_cap; i++) {
        if (w->slots[i].state != GRACE_SLOT_FREE) grace_worker_finish_close_slot(w, i);
    }
#endif
    if (grace_sock_valid(w->listen_fd)) {
        grace_evloop_del(w->ev, (int64_t)w->listen_fd);
        grace_sock_close(w->listen_fd);
        w->listen_fd = GRACE_INVALID_SOCK;
    }
    grace_iobuf_pool_free(&w->pool);
    free(w->slots); w->slots = NULL; w->slot_cap = 0;
}

#ifdef _WIN32
static DWORD WINAPI grace_http_worker_thread(LPVOID arg) {
    grace_worker_loop((GraceHttpWorker *)arg);
    return 0;
}
#else
static void *grace_http_worker_thread(void *arg) {
    grace_worker_loop((GraceHttpWorker *)arg);
    return NULL;
}
#endif

static grace_sock_t grace_http_bind_one(const char *host, int64_t port, int reuse_port, int64_t *out_bound_port) {
    grace_net_init();
    grace_sock_t srv = socket(AF_INET, SOCK_STREAM, 0);
    if (!grace_sock_valid(srv)) return GRACE_INVALID_SOCK;
    int yes = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, (int)sizeof(yes));
#ifdef SO_REUSEPORT
    if (reuse_port) {
        setsockopt(srv, SOL_SOCKET, SO_REUSEPORT, (const char *)&yes, (int)sizeof(yes));
    }
#else
    (void)reuse_port;
#endif
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    if (!host || !host[0] || strcmp(host, "127.0.0.1") == 0 || strcmp(host, "localhost") == 0) {
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    } else if (strcmp(host, "0.0.0.0") == 0) {
        addr.sin_addr.s_addr = htonl(INADDR_ANY);
    } else if (inet_pton(AF_INET, host, &addr.sin_addr) != 1) {
        addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    }
    addr.sin_port = htons((uint16_t)port);
    if (bind(srv, (struct sockaddr *)&addr, (int)sizeof(addr)) != 0) { grace_sock_close(srv); return GRACE_INVALID_SOCK; }
    if (listen(srv, 4096) != 0) { grace_sock_close(srv); return GRACE_INVALID_SOCK; }
    if (out_bound_port) {
        struct sockaddr_in bound;
        socklen_t blen = (socklen_t)sizeof(bound);
        if (getsockname(srv, (struct sockaddr *)&bound, &blen) == 0) {
            *out_bound_port = (int64_t)ntohs(bound.sin_port);
        } else {
            *out_bound_port = port;
        }
    }
    return srv;
}

static int grace_http_setup_workers(GraceHttpServer *s, const char *host, int64_t port, int default_multi) {
    grace_http_bake_static_routes(s);
    int n_req = (int)s->num_workers;
    if (n_req <= 0) {
        if (default_multi) {
#ifdef _WIN32
            n_req = 1;
#else
            long cpus = sysconf(_SC_NPROCESSORS_ONLN);
            if (cpus < 1) cpus = 1;
            if (cpus > 4) cpus = 4;
            n_req = (int)cpus;
#endif
        } else {
            n_req = 1;
        }
    }
#ifndef SO_REUSEPORT
    n_req = 1;
#endif

    int64_t bound = port;
    grace_sock_t fd0 = grace_http_bind_one(host, port, n_req > 1, &bound);
    if (!grace_sock_valid(fd0)) return -1;
    s->bound_port = bound;
    s->listen_fd = fd0;
    atomic_store(&s->stop_flag, 0);

    GraceHttpWorker *ws = (GraceHttpWorker *)calloc((size_t)n_req, sizeof(GraceHttpWorker));
    if (!ws) { grace_sock_close(fd0); s->listen_fd = GRACE_INVALID_SOCK; return -1; }

    ws[0].srv = s;
    ws[0].listen_fd = fd0;
    ws[0].ev = grace_evloop_new_worker();
    ws[0].free_head = UINT32_MAX;
    ws[0].worker_idx = 0;

    int actual = 1;
    for (int i = 1; i < n_req; i++) {
        grace_sock_t fdi = grace_http_bind_one(host, bound, 1, NULL);
        if (!grace_sock_valid(fdi)) break;
        ws[actual].srv = s;
        ws[actual].listen_fd = fdi;
        ws[actual].ev = grace_evloop_new_worker();
        ws[actual].free_head = UINT32_MAX;
        ws[actual].worker_idx = actual;
        actual++;
    }
    s->workers = ws;
    s->n_workers = actual;
#if !defined(_WIN32) && !defined(__linux__)
    if (s->tls_handler && s->tls_handler->fn) {
        for (int i = 0; i < actual; i++) {
            ws[i].stream_pool = grace_stream_pool_start();
        }
    }
#endif
    return 0;
}

static void grace_http_teardown_workers(GraceHttpServer *s) {
#ifndef _WIN32
    if (s->stream_pool) {
        grace_stream_pool_stop(s->stream_pool);
        s->stream_pool = NULL;
    }
#endif
    if (!s->workers) return;
    for (int i = 0; i < s->n_workers; i++) {
#ifndef _WIN32
        if (s->workers[i].stream_pool) {
            grace_stream_pool_stop(s->workers[i].stream_pool);
            s->workers[i].stream_pool = NULL;
        }
#endif
        if (s->workers[i].ev) {
            grace_evloop_free(s->workers[i].ev);
            s->workers[i].ev = NULL;
        }
    }
    free(s->workers);
    s->workers = NULL;
    s->n_workers = 0;
    s->listen_fd = GRACE_INVALID_SOCK;
}

int64_t grace_http_listen_host(GraceHttpServer *s, const char *host, int64_t port) {
    if (!s) return 1;
    if (grace_http_setup_workers(s, host, port, 1) < 0) return 1;
    const char *disp = (host && host[0]) ? host : "127.0.0.1";
    const char *scheme = (s->tls_handler && s->tls_handler->fn) ? "https" : "http";
    char *bname = grace_evloop_backend(s->workers[0].ev);
    printf("Grace HTTP server listening on %s://%s:%lld (%d workers, %s)\n",
           scheme, disp, (long long)s->bound_port, s->n_workers, bname ? bname : "async");
    free(bname);
    fflush(stdout);

    /* Spawn workers 1..N-1 on background threads, run worker 0 on calling thread */
    for (int i = 1; i < s->n_workers; i++) {
#ifdef _WIN32
        s->workers[i].thread = CreateThread(NULL, 0, grace_http_worker_thread, &s->workers[i], 0, NULL);
        s->workers[i].thread_started = (s->workers[i].thread != NULL);
#else
        if (pthread_create(&s->workers[i].thread, NULL, grace_http_worker_thread, &s->workers[i]) == 0) {
            s->workers[i].thread_started = 1;
        }
#endif
    }
    grace_worker_loop(&s->workers[0]);
    for (int i = 1; i < s->n_workers; i++) {
        if (s->workers[i].thread_started) {
#ifdef _WIN32
            WaitForSingleObject(s->workers[i].thread, INFINITE);
            CloseHandle(s->workers[i].thread);
#else
            pthread_join(s->workers[i].thread, NULL);
#endif
            s->workers[i].thread_started = 0;
        }
    }
    grace_http_teardown_workers(s);
    return 0;
}

int64_t grace_http_listen(GraceHttpServer *s, int64_t port) {
    return grace_http_listen_host(s, "127.0.0.1", port);
}

void grace_http_stop(GraceHttpServer *s);

int64_t grace_http_start_bg(GraceHttpServer *s, int64_t port) {
    if (!s) return -1;
    if (grace_http_setup_workers(s, "127.0.0.1", port, 0) < 0) return -1;
    for (int i = 0; i < s->n_workers; i++) {
#ifdef _WIN32
        s->workers[i].thread = CreateThread(NULL, 0, grace_http_worker_thread, &s->workers[i], 0, NULL);
        if (!s->workers[i].thread) { grace_http_stop(s); return -1; }
        s->workers[i].thread_started = 1;
#else
        if (pthread_create(&s->workers[i].thread, NULL, grace_http_worker_thread, &s->workers[i]) != 0) {
            grace_http_stop(s);
            return -1;
        }
        s->workers[i].thread_started = 1;
#endif
    }
    s->bg_running = 1;
    return s->bound_port;
}

int64_t grace_http_bound_port(GraceHttpServer *s) {
    return s ? s->bound_port : 0;
}

void grace_http_stop(GraceHttpServer *s) {
    if (!s) return;
    atomic_store(&s->stop_flag, 1);
    if (s->workers) {
        for (int i = 0; i < s->n_workers; i++) {
            if (s->tls_handler && s->tls_handler->fn && grace_sock_valid(s->workers[i].listen_fd)) {
                grace_sock_shutdown(s->workers[i].listen_fd);
            }
            if (s->workers[i].ev) grace_evloop_wake(s->workers[i].ev);
        }
    }
    if (s->bg_running && s->workers) {
        for (int i = 0; i < s->n_workers; i++) {
            if (s->workers[i].thread_started) {
#ifdef _WIN32
                WaitForSingleObject(s->workers[i].thread, INFINITE);
                CloseHandle(s->workers[i].thread);
#else
                pthread_join(s->workers[i].thread, NULL);
#endif
                s->workers[i].thread_started = 0;
            }
        }
        s->bg_running = 0;
        grace_http_teardown_workers(s);
    }
    for (int i = 0; i < 100 && atomic_load(&s->active_conns) > 0; i++) {
        grace_time_sleep_ms(5);
    }
}

void grace_http_free(GraceHttpServer *s) {
    if (!s) return;
    grace_http_stop(s);
    for (size_t i = 0; i < s->rlen; i++) {
        free(s->routes[i].method);
        free(s->routes[i].pattern);
        free(s->routes[i].ctype);
        free(s->routes[i].body);
        free(s->routes[i].baked_ka);
        free(s->routes[i].baked_close);
    }
    free(s->routes);
    free(s->static_dir);
    free(s->cors_origin);
    free(s);
}

int64_t grace_http_serve_dir(int64_t port, const char *root_dir) {
    GraceHttpServer *s = grace_http_new();
    grace_http_static_dir(s, root_dir ? root_dir : ".");
    int64_t rc = grace_http_listen(s, port);
    grace_http_free(s);
    return rc;
}

/* ---------- Zero-Dependency POSIX HTTP/1.1 Client (`HttpResp`) ---------- */

typedef struct {
    int64_t status;
    char *body;
    size_t body_len;
    GraceHttpKV *headers;
    size_t hlen, hcap;
} GraceHttpClientResp;

static char *grace_http_dechunk(const char *src, size_t len, size_t *out_len) {
    GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)len);
    size_t pos = 0;
    while (pos < len) {
        size_t nl = pos;
        while (nl + 1 < len && !(src[nl] == '\r' && src[nl + 1] == '\n')) nl++;
        if (nl + 1 >= len) break;
        size_t chunk_sz = 0;
        for (size_t i = pos; i < nl; i++) {
            int nib = hex_nibble((uint8_t)src[i]);
            if (nib < 0) break;
            chunk_sz = (chunk_sz << 4) | (size_t)nib;
        }
        pos = nl + 2;
        if (chunk_sz == 0) break;
        if (pos + chunk_sz > len) chunk_sz = len - pos;
        grace_sb_push_mem(sb, src + pos, chunk_sz);
        pos += chunk_sz;
        if (pos + 2 <= len && src[pos] == '\r' && src[pos + 1] == '\n') pos += 2;
    }
    *out_len = (size_t)sb->len;
    char *out = grace_sb_finish(sb);
    grace_sb_free(sb);
    return out;
}

GraceHttpClientResp *grace_http_client_request(
    const char *method, const char *url, const char *body, const char *ctype, const char *extra_hdrs
) {
    GraceHttpClientResp *res = (GraceHttpClientResp *)calloc(1, sizeof(GraceHttpClientResp));
    if (!res) grace_trap("oom", "failed to allocate HttpClientResp");
    if (!url || strncmp(url, "http://", 7) != 0) {
        res->body = grace_http_dup_n("", 0);
        return res;
    }
    grace_net_init();

    const char *p = url + 7;
    const char *slash = strchr(p, '/');
    const char *host_end = slash ? slash : (p + strlen(p));
    const char *colon = (const char *)memchr(p, ':', (size_t)(host_end - p));
    char host[256];
    char port_str[16] = "80";
    if (colon) {
        size_t hl = (size_t)(colon - p);
        if (hl >= sizeof(host)) hl = sizeof(host) - 1;
        memcpy(host, p, hl); host[hl] = '\0';
        size_t pl = (size_t)(host_end - (colon + 1));
        if (pl > 0 && pl < sizeof(port_str)) {
            memcpy(port_str, colon + 1, pl); port_str[pl] = '\0';
        }
    } else {
        size_t hl = (size_t)(host_end - p);
        if (hl >= sizeof(host)) hl = sizeof(host) - 1;
        memcpy(host, p, hl); host[hl] = '\0';
    }
    const char *req_path = slash ? slash : "/";

    struct addrinfo hints, *ai = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, port_str, &hints, &ai) != 0 || !ai) {
        res->body = grace_http_dup_n("", 0);
        return res;
    }
    grace_sock_t fd = GRACE_INVALID_SOCK;
    for (struct addrinfo *cur = ai; cur; cur = cur->ai_next) {
        fd = socket(cur->ai_family, cur->ai_socktype, cur->ai_protocol);
        if (!grace_sock_valid(fd)) continue;
        grace_sock_set_timeout_sec(fd, 10);
        if (connect(fd, cur->ai_addr, (int)cur->ai_addrlen) == 0) break;
        grace_sock_close(fd); fd = GRACE_INVALID_SOCK;
    }
    freeaddrinfo(ai);
    if (!grace_sock_valid(fd)) {
        res->body = grace_http_dup_n("", 0);
        return res;
    }

    size_t blen = body ? strlen(body) : 0;
    GraceStrBuilder *req_sb = grace_sb_with_capacity((int64_t)blen + 256);
    grace_sb_push_str(req_sb, (method && method[0]) ? method : "GET");
    grace_sb_push_byte(req_sb, ' ');
    grace_sb_push_str(req_sb, req_path);
    grace_sb_push_str(req_sb, " HTTP/1.1\r\nHost: ");
    grace_sb_push_str(req_sb, host);
    if (strcmp(port_str, "80") != 0) {
        grace_sb_push_byte(req_sb, ':');
        grace_sb_push_str(req_sb, port_str);
    }
    grace_sb_push_str(req_sb, "\r\nUser-Agent: Grace/0.2.9\r\nConnection: close\r\n");
    if (ctype && ctype[0]) {
        grace_sb_push_str(req_sb, "Content-Type: ");
        grace_sb_push_str(req_sb, ctype);
        grace_sb_push_mem(req_sb, "\r\n", 2);
    }
    if (blen > 0 || (method && (strcmp(method, "POST") == 0 || strcmp(method, "PUT") == 0 || strcmp(method, "PATCH") == 0))) {
        grace_sb_push_str(req_sb, "Content-Length: ");
        grace_sb_push_i64(req_sb, (int64_t)blen);
        grace_sb_push_mem(req_sb, "\r\n", 2);
    }
    if (extra_hdrs && extra_hdrs[0]) {
        grace_sb_push_str(req_sb, extra_hdrs);
        size_t ehl = strlen(extra_hdrs);
        if (ehl < 2 || extra_hdrs[ehl - 2] != '\r' || extra_hdrs[ehl - 1] != '\n') {
            grace_sb_push_mem(req_sb, "\r\n", 2);
        }
    }
    grace_sb_push_mem(req_sb, "\r\n", 2);
    if (blen > 0) grace_sb_push_mem(req_sb, body, blen);
    grace_http_send_all(fd, req_sb->data, (size_t)req_sb->len);
    grace_sb_free(req_sb);

    GraceStrBuilder *raw = grace_sb_with_capacity(4096);
    char chunk[4096];
    for (;;) {
#ifdef _WIN32
        int n = recv(fd, chunk, (int)sizeof(chunk), 0);
        if (n > 0) grace_sb_push_mem(raw, chunk, (size_t)n);
        else break;
#else
        ssize_t n = recv(fd, chunk, sizeof(chunk), 0);
        if (n > 0) grace_sb_push_mem(raw, chunk, (size_t)n);
        else if (n < 0 && errno == EINTR) continue;
        else break;
#endif
    }
    grace_sock_close(fd);

    char *data = grace_sb_finish(raw);
    size_t dlen = (size_t)raw->len;
    grace_sb_free(raw);

    const char *hdr_end = NULL;
    for (size_t i = 0; i + 3 < dlen; i++) {
        if (data[i] == '\r' && data[i+1] == '\n' && data[i+2] == '\r' && data[i+3] == '\n') {
            hdr_end = data + i;
            break;
        }
    }
    if (!hdr_end) {
        free(data);
        res->body = grace_http_dup_n("", 0);
        return res;
    }

    int st_code = 0;
    sscanf(data, "HTTP/%*d.%*d %d", &st_code);
    res->status = (int64_t)st_code;

    int is_chunked = 0;
    const char *line = strstr(data, "\r\n");
    if (line && line < hdr_end) {
        const char *hp = line + 2;
        while (hp < hdr_end) {
            const char *nl = strstr(hp, "\r\n");
            if (!nl || nl > hdr_end) break;
            const char *col = (const char *)memchr(hp, ':', (size_t)(nl - hp));
            if (col) {
                char *k = grace_http_dup_n(hp, (size_t)(col - hp));
                const char *vs = col + 1;
                while (vs < nl && (*vs == ' ' || *vs == '\t')) vs++;
                const char *ve = nl;
                while (ve > vs && (ve[-1] == ' ' || ve[-1] == '\t')) ve--;
                char *v = grace_http_dup_n(vs, (size_t)(ve - vs));
                if (grace_ascii_ieq(k, "transfer-encoding") && strstr(v, "chunked")) {
                    is_chunked = 1;
                }
                grace_http_kv_push(&res->headers, &res->hlen, &res->hcap, k, v);
                free(k);
                free(v);
            }
            hp = nl + 2;
        }
    }

    const char *body_start = hdr_end + 4;
    size_t raw_blen = dlen - (size_t)(body_start - data);
    if (is_chunked) {
        res->body = grace_http_dechunk(body_start, raw_blen, &res->body_len);
    } else {
        res->body = grace_http_dup_n(body_start, raw_blen);
        res->body_len = raw_blen;
    }
    free(data);
    return res;
}
#endif

int64_t grace_http_cresp_status(GraceHttpClientResp *r) { return r ? r->status : 0; }
int64_t grace_http_cresp_ok(GraceHttpClientResp *r)     { return (r && r->status >= 200 && r->status < 300) ? 1 : 0; }
char *grace_http_cresp_body(GraceHttpClientResp *r)     { return grace_http_dup_n(r ? r->body : "", r ? r->body_len : 0); }

char *grace_http_cresp_header(GraceHttpClientResp *r, const char *name) {
    if (!r || !name) return grace_http_dup_n("", 0);
    for (size_t i = 0; i < r->hlen; i++) {
        if (grace_ascii_ieq(r->headers[i].k, name)) return grace_http_dup(r->headers[i].v);
    }
    return grace_http_dup_n("", 0);
}

GraceJsonDoc *grace_http_cresp_json(GraceHttpClientResp *r) {
    return grace_json_parse((r && r->body) ? r->body : "");
}

void grace_http_cresp_free(GraceHttpClientResp *r) {
    if (!r) return;
    free(r->body);
    grace_http_kv_free(r->headers, r->hlen);
    free(r);
}

GraceHttpClientResp *grace_http_cresp_from_parts(int64_t status, const char *headers_raw, GraceBytes *body) {
    GraceHttpClientResp *res = (GraceHttpClientResp *)calloc(1, sizeof(GraceHttpClientResp));
    if (!res) grace_trap("oom", "failed to allocate HttpClientResp");
    res->status = status;
    if (body && body->len > 0) {
        res->body = grace_http_dup_n((const char *)body->data, (size_t)body->len);
        res->body_len = (size_t)body->len;
    } else {
        res->body = grace_http_dup_n("", 0);
        res->body_len = 0;
    }
    if (headers_raw && headers_raw[0]) {
        const char *p = headers_raw;
        while (*p) {
            const char *nl = strchr(p, '\n');
            const char *le = nl ? nl : (p + strlen(p));
            if (le > p && le[-1] == '\r') le--;
            const char *col = (const char *)memchr(p, ':', (size_t)(le - p));
            if (col) {
                char *k = grace_http_dup_n(p, (size_t)(col - p));
                const char *vs = col + 1;
                while (vs < le && (*vs == ' ' || *vs == '\t')) vs++;
                const char *ve = le;
                while (ve > vs && (ve[-1] == ' ' || ve[-1] == '\t')) ve--;
                char *v = grace_http_dup_n(vs, (size_t)(ve - vs));
                grace_http_kv_push(&res->headers, &res->hlen, &res->hcap, k, v);
                free(k); free(v);
            }
            if (!nl) break;
            p = nl + 1;
        }
    }
    return res;
}
