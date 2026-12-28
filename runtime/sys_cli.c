/* ============================================================================
 * Grace Native OS, CLI, Process, Directory & StrVec Runtime (`std.sys`, `std.fs`, `std.str`)
 * ============================================================================
 * Portable POSIX C11 runtime powering the self-hosted Grace compiler & CLI
 * across Linux (x86_64/aarch64) and macOS (arm64/x86_64) with zero dependencies.
 */

#include <dirent.h>
#include <limits.h>
#include <poll.h>
#include <sys/wait.h>

/* ---------- Owned String Vector (`StrVec`) ---------- */

typedef struct {
    char **data;
    int64_t len;
    int64_t cap;
} GraceStrVec;

static char *grace_dup_n(const char *s, size_t n) {
    char *out = (char *)malloc(n + 1);
    if (!out) grace_trap("oom", "failed to allocate string");
    if (n > 0 && s) memcpy(out, s, n);
    out[n] = '\0';
    return out;
}

static char *grace_dup_cstr(const char *s) {
    if (!s) return grace_dup_n("", 0);
    return grace_dup_n(s, strlen(s));
}

GraceStrVec *grace_strvec_with_capacity(int64_t cap) {
    GraceStrVec *v = (GraceStrVec *)malloc(sizeof(GraceStrVec));
    if (!v) grace_trap("oom", "failed to allocate StrVec");
    if (cap < 4) cap = 4;
    v->data = (char **)malloc((size_t)cap * sizeof(char *));
    if (!v->data) grace_trap("oom", "failed to allocate StrVec buffer");
    v->len = 0;
    v->cap = cap;
    return v;
}

GraceStrVec *grace_strvec_new(void) { return grace_strvec_with_capacity(8); }

void grace_strvec_push(GraceStrVec *v, const char *s) {
    if (!v) return;
    if (v->len >= v->cap) {
        int64_t nc = v->cap ? v->cap * 2 : 8;
        v->data = (char **)realloc(v->data, (size_t)nc * sizeof(char *));
        if (!v->data) grace_trap("oom", "failed to grow StrVec");
        v->cap = nc;
    }
    v->data[v->len++] = grace_dup_cstr(s);
}

char *grace_strvec_get(GraceStrVec *v, int64_t idx) {
    if (!v || idx < 0 || idx >= v->len) return grace_dup_n("", 0);
    return grace_dup_cstr(v->data[idx]);
}

void grace_strvec_set(GraceStrVec *v, int64_t idx, const char *s) {
    if (!v || idx < 0 || idx >= v->len) return;
    free(v->data[idx]);
    v->data[idx] = grace_dup_cstr(s);
}

int64_t grace_strvec_len(GraceStrVec *v) { return v ? v->len : 0; }

char *grace_strvec_pop(GraceStrVec *v) {
    if (!v || v->len <= 0) return grace_dup_n("", 0);
    char *s = v->data[--v->len];
    return s;
}

void grace_strvec_clear(GraceStrVec *v) {
    if (!v) return;
    for (int64_t i = 0; i < v->len; i++) free(v->data[i]);
    v->len = 0;
}

static int grace_strvec_cmp(const void *a, const void *b) {
    const char *sa = *(const char *const *)a;
    const char *sb = *(const char *const *)b;
    return strcmp(sa ? sa : "", sb ? sb : "");
}

void grace_strvec_sort(GraceStrVec *v) {
    if (!v || v->len <= 1) return;
    qsort(v->data, (size_t)v->len, sizeof(char *), grace_strvec_cmp);
}

char *grace_strvec_join(GraceStrVec *v, const char *sep) {
    if (!v || v->len <= 0) return grace_dup_n("", 0);
    if (!sep) sep = "";
    size_t slen = strlen(sep);
    size_t total = 0;
    for (int64_t i = 0; i < v->len; i++) {
        if (i > 0) total += slen;
        total += strlen(v->data[i]);
    }
    char *out = (char *)malloc(total + 1);
    if (!out) grace_trap("oom", "failed to allocate join buffer");
    size_t pos = 0;
    for (int64_t i = 0; i < v->len; i++) {
        if (i > 0 && slen > 0) { memcpy(out + pos, sep, slen); pos += slen; }
        size_t n = strlen(v->data[i]);
        if (n > 0) { memcpy(out + pos, v->data[i], n); pos += n; }
    }
    out[pos] = '\0';
    return out;
}

void grace_strvec_free(GraceStrVec *v) {
    if (!v) return;
    for (int64_t i = 0; i < v->len; i++) free(v->data[i]);
    free(v->data);
    free(v);
}

/* ---------- Extra String & StringBuilder Kernels ---------- */

int64_t grace_str_byte_at(const char *s, int64_t idx) {
    if (!s || idx < 0) return -1;
    /* Callers in lexer check idx < len first; guard null terminator safely */
    return (int64_t)(uint8_t)s[idx];
}

char *grace_str_slice(const char *s, int64_t start, int64_t end) {
    if (!s) return grace_dup_n("", 0);
    int64_t n = (int64_t)strlen(s);
    if (start < 0) start = 0;
    if (end > n) end = n;
    if (end <= start) return grace_dup_n("", 0);
    return grace_dup_n(s + start, (size_t)(end - start));
}

char *grace_str_concat(const char *a, const char *b) {
    if (!a) a = "";
    if (!b) b = "";
    size_t la = strlen(a), lb = strlen(b);
    char *out = (char *)malloc(la + lb + 1);
    if (!out) grace_trap("oom", "failed to allocate concat");
    memcpy(out, a, la);
    memcpy(out + la, b, lb + 1);
    return out;
}

char *grace_str_from_byte(int64_t b) {
    char *out = (char *)malloc(2);
    out[0] = (char)(b & 0xFF);
    out[1] = '\0';
    return out;
}

int64_t grace_str_find_from(const char *hay, const char *needle, int64_t from) {
    if (!hay || !needle) return -1;
    int64_t hlen = (int64_t)strlen(hay);
    if (from < 0) from = 0;
    if (from > hlen) return -1;
    if (!needle[0]) return from;
    const char *p = strstr(hay + from, needle);
    return p ? (int64_t)(p - hay) : -1;
}

char *grace_str_replace_all(const char *s, const char *from, const char *to) {
    if (!s) return grace_dup_n("", 0);
    if (!from || !from[0]) return grace_dup_cstr(s);
    if (!to) to = "";
    size_t flen = strlen(from), tlen = strlen(to);
    GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)strlen(s) + 32);
    const char *cur = s;
    for (;;) {
        const char *hit = strstr(cur, from);
        if (!hit) {
            grace_sb_push_str(sb, cur);
            break;
        }
        if (hit > cur) grace_sb_push_mem(sb, cur, (size_t)(hit - cur));
        if (tlen > 0) grace_sb_push_mem(sb, to, tlen);
        cur = hit + flen;
    }
    return grace_html_into_str(sb);
}

int64_t grace_str_parse_f64_bits(const char *s) {
    if (!s) return 0;
    double d = strtod(s, NULL);
    int64_t bits = 0;
    memcpy(&bits, &d, sizeof(double));
    return bits;
}

void grace_sb_push_slice(GraceStrBuilder *sb, const char *s, int64_t start, int64_t end) {
    if (!sb || !s || end <= start) return;
    if (start < 0) start = 0;
    grace_sb_push_mem(sb, s + start, (size_t)(end - start));
}

void grace_io_eprint(const char *s) { if (s) fputs(s, stderr); }

/* ---------- Extended Filesystem & Path Kernels ---------- */

int64_t grace_fs_is_file(const char *path) {
    if (!path) return 0;
    struct stat st;
    return (stat(path, &st) == 0 && S_ISREG(st.st_mode)) ? 1 : 0;
}

int64_t grace_fs_is_dir(const char *path) {
    if (!path) return 0;
    struct stat st;
    return (stat(path, &st) == 0 && S_ISDIR(st.st_mode)) ? 1 : 0;
}

int64_t grace_fs_mtime_sec(const char *path) {
    if (!path) return 0;
    struct stat st;
    if (stat(path, &st) != 0) return 0;
    return (int64_t)st.st_mtime;
}

int64_t grace_fs_rename(const char *from, const char *to) {
    if (!from || !to) return 0;
    return rename(from, to) == 0 ? 1 : 0;
}

int64_t grace_fs_hard_link(const char *src, const char *dst) {
    if (!src || !dst) return 0;
    return link(src, dst) == 0 ? 1 : 0;
}

int64_t grace_fs_chmod_exec(const char *path) {
    if (!path) return 0;
    return chmod(path, 0755) == 0 ? 1 : 0;
}

static int grace_rm_rec(const char *path) {
    struct stat st;
    if (lstat(path, &st) != 0) return 0;
    if (S_ISDIR(st.st_mode)) {
        DIR *d = opendir(path);
        if (!d) return 0;
        struct dirent *ent;
        while ((ent = readdir(d)) != NULL) {
            if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
            size_t lp = strlen(path), ln = strlen(ent->d_name);
            char *sub = (char *)malloc(lp + 1 + ln + 1);
            memcpy(sub, path, lp);
            sub[lp] = '/';
            memcpy(sub + lp + 1, ent->d_name, ln + 1);
            grace_rm_rec(sub);
            free(sub);
        }
        closedir(d);
        return rmdir(path) == 0 ? 1 : 0;
    }
    return unlink(path) == 0 ? 1 : 0;
}

int64_t grace_fs_remove_all(const char *path) {
    if (!path || !path[0]) return 0;
    return grace_rm_rec(path);
}

GraceStrVec *grace_fs_list_dir(const char *path) {
    GraceStrVec *v = grace_strvec_new();
    if (!path || !path[0]) return v;
    DIR *d = opendir(path);
    if (!d) return v;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
        grace_strvec_push(v, ent->d_name);
    }
    closedir(d);
    grace_strvec_sort(v);
    return v;
}

char *grace_fs_path_parent(const char *path) {
    if (!path || !path[0]) return grace_dup_n("", 0);
    size_t len = strlen(path);
    while (len > 1 && path[len - 1] == '/') len--;
    const char *slash = NULL;
    for (size_t i = len; i > 0; i--) {
        if (path[i - 1] == '/') { slash = path + (i - 1); break; }
    }
    if (!slash) return grace_dup_n("", 0);
    if (slash == path) return grace_dup_n("/", 1);
    return grace_dup_n(path, (size_t)(slash - path));
}

char *grace_fs_path_stem(const char *path) {
    if (!path || !path[0]) return grace_dup_n("", 0);
    size_t len = strlen(path);
    while (len > 1 && path[len - 1] == '/') len--;
    size_t start = 0;
    for (size_t i = len; i > 0; i--) {
        if (path[i - 1] == '/') { start = i; break; }
    }
    size_t dot = len;
    for (size_t i = len; i > start + 1; i--) {
        if (path[i - 1] == '.') { dot = i - 1; break; }
    }
    return grace_dup_n(path + start, dot - start);
}

char *grace_fs_path_ext(const char *path) {
    if (!path || !path[0]) return grace_dup_n("", 0);
    size_t len = strlen(path);
    size_t start = 0;
    for (size_t i = len; i > 0; i--) {
        if (path[i - 1] == '/') { start = i; break; }
    }
    for (size_t i = len; i > start + 1; i--) {
        if (path[i - 1] == '.') return grace_dup_n(path + i, len - i);
    }
    return grace_dup_n("", 0);
}

char *grace_fs_path_join(const char *a, const char *b) {
    if (!a || !a[0]) return grace_dup_cstr(b);
    if (!b || !b[0]) return grace_dup_cstr(a);
    if (b[0] == '/') return grace_dup_cstr(b);
    size_t la = strlen(a), lb = strlen(b);
    int has_slash = (a[la - 1] == '/');
    char *out = (char *)malloc(la + (has_slash ? 0 : 1) + lb + 1);
    memcpy(out, a, la);
    if (!has_slash) out[la++] = '/';
    memcpy(out + la, b, lb + 1);
    return out;
}

/* ---------- CLI Args, Env, Process Execution & Stdio (`std.sys`) ---------- */

static int g_grace_argc = 0;
static char **g_grace_argv = NULL;
static char *g_last_stdout = NULL;
static char *g_last_stderr = NULL;
static int g_stdin_eof = 0;

void grace_sys_init_args(int32_t argc, char **argv) {
    g_grace_argc = (int)argc;
    g_grace_argv = argv;
}

int64_t grace_sys_argc(void) { return (int64_t)g_grace_argc; }

char *grace_sys_arg(int64_t idx) {
    if (idx < 0 || idx >= g_grace_argc || !g_grace_argv) return grace_dup_n("", 0);
    return grace_dup_cstr(g_grace_argv[idx]);
}

char *grace_sys_env(const char *name) {
    if (!name || !name[0]) return grace_dup_n("", 0);
    const char *v = getenv(name);
    return v ? grace_dup_cstr(v) : grace_dup_n("", 0);
}

int64_t grace_sys_has_env(const char *name) {
    if (!name || !name[0]) return 0;
    return getenv(name) != NULL ? 1 : 0;
}

int64_t grace_sys_pid(void) { return (int64_t)getpid(); }

char *grace_sys_arch(void) {
#if defined(__aarch64__) || defined(_M_ARM64)
    return grace_dup_cstr("aarch64");
#elif defined(__x86_64__) || defined(_M_X64)
    return grace_dup_cstr("x86_64");
#else
    return grace_dup_cstr("unknown");
#endif
}

char *grace_sys_os(void) {
#if defined(__APPLE__)
    return grace_dup_cstr("macos");
#elif defined(__linux__)
    return grace_dup_cstr("linux");
#else
    return grace_dup_cstr("unix");
#endif
}

char *grace_sys_cwd(void) {
    char buf[4096];
    if (getcwd(buf, sizeof(buf))) return grace_dup_cstr(buf);
    return grace_dup_n(".", 1);
}

char *grace_sys_temp_dir(void) {
    const char *t = getenv("TMPDIR");
    if (t && t[0]) return grace_dup_cstr(t);
    return grace_dup_cstr("/tmp");
}

char *grace_sys_find_in_path(const char *bin) {
    if (!bin || !bin[0]) return grace_dup_n("", 0);
    if (strchr(bin, '/')) {
        return (access(bin, X_OK) == 0) ? grace_dup_cstr(bin) : grace_dup_n("", 0);
    }
    const char *path = getenv("PATH");
    if (!path) return grace_dup_n("", 0);
    size_t blen = strlen(bin);
    const char *p = path;
    while (*p) {
        const char *col = strchr(p, ':');
        size_t dlen = col ? (size_t)(col - p) : strlen(p);
        if (dlen > 0) {
            char *cand = (char *)malloc(dlen + 1 + blen + 1);
            memcpy(cand, p, dlen);
            cand[dlen] = '/';
            memcpy(cand + dlen + 1, bin, blen + 1);
            struct stat st;
            if (stat(cand, &st) == 0 && S_ISREG(st.st_mode) && access(cand, X_OK) == 0) {
                return cand;
            }
            free(cand);
        }
        if (!col) break;
        p = col + 1;
    }
    return grace_dup_n("", 0);
}

int64_t grace_sys_exec_argv(GraceStrVec *argv) {
    if (!argv || argv->len <= 0) return -1;
    char **args = (char **)malloc((size_t)(argv->len + 1) * sizeof(char *));
    for (int64_t i = 0; i < argv->len; i++) args[i] = argv->data[i];
    args[argv->len] = NULL;
    fflush(stdout);
    fflush(stderr);
    pid_t pid = fork();
    if (pid < 0) { free(args); return -1; }
    if (pid == 0) {
        execvp(args[0], args);
        _exit(127);
    }
    free(args);
    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return -1;
    }
    if (WIFEXITED(status)) return (int64_t)WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return (int64_t)(128 + WTERMSIG(status));
    return -1;
}

int64_t grace_sys_exec_capture_stdin(GraceStrVec *argv, const char *stdin_data) {
    free(g_last_stdout); g_last_stdout = NULL;
    free(g_last_stderr); g_last_stderr = NULL;
    if (!argv || argv->len <= 0) return -1;

    int in_pipe[2] = {-1, -1}, out_pipe[2] = {-1, -1}, err_pipe[2] = {-1, -1};
    int has_in = (stdin_data != NULL);
    if (has_in && pipe(in_pipe) != 0) return -1;
    if (pipe(out_pipe) != 0) { if (has_in) { close(in_pipe[0]); close(in_pipe[1]); } return -1; }
    if (pipe(err_pipe) != 0) {
        if (has_in) { close(in_pipe[0]); close(in_pipe[1]); }
        close(out_pipe[0]); close(out_pipe[1]);
        return -1;
    }

    char **args = (char **)malloc((size_t)(argv->len + 1) * sizeof(char *));
    for (int64_t i = 0; i < argv->len; i++) args[i] = argv->data[i];
    args[argv->len] = NULL;

    fflush(stdout);
    fflush(stderr);
    pid_t pid = fork();
    if (pid < 0) {
        free(args);
        if (has_in) { close(in_pipe[0]); close(in_pipe[1]); }
        close(out_pipe[0]); close(out_pipe[1]);
        close(err_pipe[0]); close(err_pipe[1]);
        return -1;
    }
    if (pid == 0) {
        if (has_in) {
            dup2(in_pipe[0], STDIN_FILENO);
            close(in_pipe[0]); close(in_pipe[1]);
        }
        dup2(out_pipe[1], STDOUT_FILENO);
        dup2(err_pipe[1], STDERR_FILENO);
        close(out_pipe[0]); close(out_pipe[1]);
        close(err_pipe[0]); close(err_pipe[1]);
        execvp(args[0], args);
        _exit(127);
    }
    free(args);
    if (has_in) close(in_pipe[0]);
    close(out_pipe[1]);
    close(err_pipe[1]);

    if (has_in) {
        int fl = fcntl(in_pipe[1], F_GETFL, 0);
        fcntl(in_pipe[1], F_SETFL, fl | O_NONBLOCK);
    }
    fcntl(out_pipe[0], F_SETFL, fcntl(out_pipe[0], F_GETFL, 0) | O_NONBLOCK);
    fcntl(err_pipe[0], F_SETFL, fcntl(err_pipe[0], F_GETFL, 0) | O_NONBLOCK);

    size_t in_len = has_in ? strlen(stdin_data) : 0;
    size_t in_off = 0;
    int in_open = has_in;
    if (in_open && in_len == 0) { close(in_pipe[1]); in_open = 0; }
    int out_open = 1, err_open = 1;

    GraceStrBuilder *sb_out = grace_sb_with_capacity(256);
    GraceStrBuilder *sb_err = grace_sb_with_capacity(256);
    char buf[4096];

    /* Avoid SIGPIPE if child exits early */
    signal(SIGPIPE, SIG_IGN);

    while (in_open || out_open || err_open) {
        struct pollfd fds[3];
        int nfds = 0;
        int idx_in = -1, idx_out = -1, idx_err = -1;
        if (in_open)  { idx_in  = nfds; fds[nfds].fd = in_pipe[1];  fds[nfds].events = POLLOUT; nfds++; }
        if (out_open) { idx_out = nfds; fds[nfds].fd = out_pipe[0]; fds[nfds].events = POLLIN;  nfds++; }
        if (err_open) { idx_err = nfds; fds[nfds].fd = err_pipe[0]; fds[nfds].events = POLLIN;  nfds++; }
        int pr = poll(fds, (nfds_t)nfds, -1);
        if (pr < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (idx_in >= 0 && (fds[idx_in].revents & (POLLOUT | POLLERR | POLLHUP))) {
            ssize_t w = write(in_pipe[1], stdin_data + in_off, in_len - in_off);
            if (w > 0) {
                in_off += (size_t)w;
                if (in_off >= in_len) { close(in_pipe[1]); in_open = 0; }
            } else if (w < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                close(in_pipe[1]); in_open = 0;
            }
        }
        if (idx_out >= 0 && (fds[idx_out].revents & (POLLIN | POLLHUP | POLLERR))) {
            for (;;) {
                ssize_t r = read(out_pipe[0], buf, sizeof(buf));
                if (r > 0) grace_sb_push_mem(sb_out, buf, (size_t)r);
                else if (r == 0) { close(out_pipe[0]); out_open = 0; break; }
                else if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                else if (errno == EINTR) continue;
                else { close(out_pipe[0]); out_open = 0; break; }
            }
        }
        if (idx_err >= 0 && (fds[idx_err].revents & (POLLIN | POLLHUP | POLLERR))) {
            for (;;) {
                ssize_t r = read(err_pipe[0], buf, sizeof(buf));
                if (r > 0) grace_sb_push_mem(sb_err, buf, (size_t)r);
                else if (r == 0) { close(err_pipe[0]); err_open = 0; break; }
                else if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                else if (errno == EINTR) continue;
                else { close(err_pipe[0]); err_open = 0; break; }
            }
        }
    }
    if (in_open) close(in_pipe[1]);
    if (out_open) close(out_pipe[0]);
    if (err_open) close(err_pipe[0]);

    g_last_stdout = grace_html_into_str(sb_out);
    g_last_stderr = grace_html_into_str(sb_err);

    int status = 0;
    while (waitpid(pid, &status, 0) < 0) {
        if (errno != EINTR) return -1;
    }
    if (WIFEXITED(status)) return (int64_t)WEXITSTATUS(status);
    if (WIFSIGNALED(status)) return (int64_t)(128 + WTERMSIG(status));
    return -1;
}

int64_t grace_sys_exec_capture(GraceStrVec *argv) {
    return grace_sys_exec_capture_stdin(argv, NULL);
}

char *grace_sys_last_stdout(void) { return grace_dup_cstr(g_last_stdout); }
char *grace_sys_last_stderr(void) { return grace_dup_cstr(g_last_stderr); }

char *grace_sys_read_stdin_line(void) {
    GraceStrBuilder *sb = grace_sb_with_capacity(128);
    int ch;
    int got = 0;
    while ((ch = fgetc(stdin)) != EOF) {
        got = 1;
        if (ch == '\n') break;
        if (ch != '\r') grace_sb_push_byte(sb, ch);
    }
    if (!got && feof(stdin)) g_stdin_eof = 1;
    return grace_html_into_str(sb);
}

int64_t grace_sys_stdin_eof(void) { return (g_stdin_eof || feof(stdin)) ? 1 : 0; }

char *grace_sys_read_stdin_bytes(int64_t n) {
    if (n <= 0) return grace_dup_n("", 0);
    char *buf = (char *)malloc((size_t)n + 1);
    size_t got = fread(buf, 1, (size_t)n, stdin);
    if (got == 0 && feof(stdin)) g_stdin_eof = 1;
    buf[got] = '\0';
    return buf;
}

__attribute__((noreturn))
void grace_sys_exit(int64_t code) {
    exit((int)(code & 0xFF));
}
