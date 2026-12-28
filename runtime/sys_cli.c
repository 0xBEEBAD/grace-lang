/* ============================================================================
 * Grace Native OS, CLI, Process, Directory & StrVec Runtime (`std.sys`, `std.fs`, `std.str`)
 * ============================================================================
 * Portable POSIX C11 runtime powering the self-hosted Grace compiler & CLI
 * across Linux (x86_64/aarch64) and macOS (arm64/x86_64) with zero dependencies.
 */

#include <dirent.h>
#include <limits.h>
#include <poll.h>
#include <regex.h>
#include <sys/ioctl.h>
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

int64_t grace_sys_cpu_count(void) {
    long n = sysconf(_SC_NPROCESSORS_ONLN);
    return (n > 0) ? (int64_t)n : 4;
}

int64_t grace_sys_exec_parallel(GraceStrVec *cmds, int64_t max_jobs) {
    free(g_last_stdout); g_last_stdout = NULL;
    free(g_last_stderr); g_last_stderr = NULL;
    if (!cmds || cmds->len <= 0) return 0;

    int64_t total = cmds->len;
    if (max_jobs <= 0) max_jobs = grace_sys_cpu_count();
    if (max_jobs > 16) max_jobs = 16;
    if (max_jobs > total) max_jobs = total;

    typedef struct {
        pid_t pid;
        char err_path[128];
    } GraceParSlot;

    GraceParSlot *slots = (GraceParSlot *)calloc((size_t)max_jobs, sizeof(GraceParSlot));
    if (!slots) return -1;

    GraceStrBuilder *err_sb = grace_sb_with_capacity(256);
    int64_t first_rc = 0;
    int64_t next_idx = 0;
    int64_t active = 0;
    long my_pid = (long)getpid();
    const char *tdir = getenv("TMPDIR");
    if (!tdir || !tdir[0]) tdir = "/tmp";

    while (next_idx < total || active > 0) {
        while (active < max_jobs && next_idx < total) {
            int64_t free_s = -1;
            for (int64_t s = 0; s < max_jobs; s++) {
                if (slots[s].pid == 0) { free_s = s; break; }
            }
            if (free_s < 0) break;

            const char *spec = cmds->data[next_idx];
            snprintf(slots[free_s].err_path, sizeof(slots[free_s].err_path),
                     "%s/grace_par_%ld_%lld.err", tdir, my_pid, (long long)next_idx);

            /* Parse newline-separated argv from spec */
            size_t slen = spec ? strlen(spec) : 0;
            char *copy = (char *)malloc(slen + 1);
            if (!copy) { first_rc = -1; next_idx++; continue; }
            if (slen > 0) memcpy(copy, spec, slen);
            copy[slen] = '\0';

            size_t acap = 16, alen = 0;
            char **cargv = (char **)malloc(acap * sizeof(char *));
            char *p = copy;
            while (*p) {
                char *nl = strchr(p, '\n');
                if (nl) *nl = '\0';
                if (alen + 2 >= acap) {
                    acap *= 2;
                    cargv = (char **)realloc(cargv, acap * sizeof(char *));
                }
                cargv[alen++] = p;
                if (!nl) break;
                p = nl + 1;
            }
            cargv[alen] = NULL;

            pid_t pid = fork();
            if (pid == 0) {
                int efd = open(slots[free_s].err_path, O_CREAT | O_WRONLY | O_TRUNC, 0600);
                if (efd >= 0) {
                    dup2(efd, STDERR_FILENO);
                    close(efd);
                }
                int devnull = open("/dev/null", O_WRONLY);
                if (devnull >= 0) {
                    dup2(devnull, STDOUT_FILENO);
                    close(devnull);
                }
                if (alen > 0) execvp(cargv[0], cargv);
                _exit(127);
            }
            free(cargv);
            free(copy);
            if (pid > 0) {
                slots[free_s].pid = pid;
                active++;
            } else {
                unlink(slots[free_s].err_path);
                if (first_rc == 0) first_rc = -1;
            }
            next_idx++;
        }

        if (active > 0) {
            int st = 0;
            pid_t done = waitpid(-1, &st, 0);
            if (done < 0) {
                if (errno == EINTR) continue;
                break;
            }
            for (int64_t s = 0; s < max_jobs; s++) {
                if (slots[s].pid == done) {
                    slots[s].pid = 0;
                    active--;
                    int64_t rc = 0;
                    if (WIFEXITED(st)) rc = (int64_t)WEXITSTATUS(st);
                    else if (WIFSIGNALED(st)) rc = (int64_t)(128 + WTERMSIG(st));
                    if (rc != 0) {
                        if (first_rc == 0) first_rc = rc;
                        int efd = open(slots[s].err_path, O_RDONLY);
                        if (efd >= 0) {
                            char ebuf[4096];
                            ssize_t nr;
                            while ((nr = read(efd, ebuf, sizeof(ebuf))) > 0) {
                                grace_sb_push_mem(err_sb, ebuf, (size_t)nr);
                            }
                            close(efd);
                        }
                    }
                    unlink(slots[s].err_path);
                    break;
                }
            }
        }
    }

    free(slots);
    if (err_sb->len > 0) {
        g_last_stderr = grace_sb_finish(err_sb);
    }
    grace_sb_free(err_sb);
    return first_rc;
}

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

/* ---------- Rich String Helpers (`std.str`) ---------- */

GraceStrVec *grace_str_split(const char *s, const char *delim) {
    GraceStrVec *v = grace_strvec_new();
    if (!s) return v;
    if (!delim || !delim[0]) {
        size_t n = strlen(s);
        for (size_t i = 0; i < n; i++) {
            char ch[2] = {s[i], '\0'};
            grace_strvec_push(v, ch);
        }
        return v;
    }
    size_t dlen = strlen(delim);
    const char *cur = s;
    for (;;) {
        const char *hit = strstr(cur, delim);
        if (!hit) {
            grace_strvec_push(v, cur);
            break;
        }
        char *part = grace_dup_n(cur, (size_t)(hit - cur));
        grace_strvec_push(v, part);
        free(part);
        cur = hit + dlen;
    }
    return v;
}

GraceStrVec *grace_str_lines(const char *s) {
    GraceStrVec *v = grace_strvec_new();
    if (!s || !s[0]) return v;
    const char *cur = s;
    while (*cur) {
        const char *nl = strchr(cur, '\n');
        size_t len = nl ? (size_t)(nl - cur) : strlen(cur);
        if (len > 0 && cur[len - 1] == '\r') len--;
        char *line = grace_dup_n(cur, len);
        grace_strvec_push(v, line);
        free(line);
        if (!nl) break;
        cur = nl + 1;
    }
    return v;
}

char *grace_str_repeat(const char *s, int64_t count) {
    if (!s || !s[0] || count <= 0) return grace_dup_n("", 0);
    size_t slen = strlen(s);
    size_t total = slen * (size_t)count;
    char *out = (char *)malloc(total + 1);
    if (!out) grace_trap("oom", "failed to allocate str_repeat");
    for (int64_t i = 0; i < count; i++) {
        memcpy(out + (size_t)i * slen, s, slen);
    }
    out[total] = '\0';
    return out;
}

char *grace_str_pad_left(const char *s, int64_t width, const char *pad) {
    if (!s) s = "";
    size_t slen = strlen(s);
    if (width <= (int64_t)slen) return grace_dup_cstr(s);
    char pc = (pad && pad[0]) ? pad[0] : ' ';
    size_t add = (size_t)width - slen;
    char *out = (char *)malloc((size_t)width + 1);
    memset(out, (unsigned char)pc, add);
    memcpy(out + add, s, slen + 1);
    return out;
}

char *grace_str_pad_right(const char *s, int64_t width, const char *pad) {
    if (!s) s = "";
    size_t slen = strlen(s);
    if (width <= (int64_t)slen) return grace_dup_cstr(s);
    char pc = (pad && pad[0]) ? pad[0] : ' ';
    size_t add = (size_t)width - slen;
    char *out = (char *)malloc((size_t)width + 1);
    memcpy(out, s, slen);
    memset(out + slen, (unsigned char)pc, add);
    out[width] = '\0';
    return out;
}

int64_t grace_str_rfind(const char *hay, const char *needle) {
    if (!hay || !needle) return -1;
    size_t hlen = strlen(hay), nlen = strlen(needle);
    if (nlen == 0) return (int64_t)hlen;
    if (nlen > hlen) return -1;
    for (size_t i = hlen - nlen + 1; i > 0; i--) {
        if (memcmp(hay + (i - 1), needle, nlen) == 0) return (int64_t)(i - 1);
    }
    return -1;
}

char *grace_str_strip_prefix(const char *s, const char *prefix) {
    if (!s) return grace_dup_n("", 0);
    if (!prefix || !prefix[0]) return grace_dup_cstr(s);
    size_t plen = strlen(prefix);
    if (strncmp(s, prefix, plen) == 0) return grace_dup_cstr(s + plen);
    return grace_dup_cstr(s);
}

char *grace_str_strip_suffix(const char *s, const char *suffix) {
    if (!s) return grace_dup_n("", 0);
    if (!suffix || !suffix[0]) return grace_dup_cstr(s);
    size_t slen = strlen(s), xlen = strlen(suffix);
    if (slen >= xlen && memcmp(s + slen - xlen, suffix, xlen) == 0) {
        return grace_dup_n(s, slen - xlen);
    }
    return grace_dup_cstr(s);
}

int64_t grace_str_parse_f64_or(const char *s, int64_t def_bits) {
    if (!s || !s[0]) return def_bits;
    char *end = NULL;
    double d = strtod(s, &end);
    if (end == s) return def_bits;
    int64_t bits = 0;
    memcpy(&bits, &d, sizeof(double));
    return bits;
}

/* ---------- String -> String Hash Dictionary (`Dict`) ---------- */

typedef struct {
    char *k;
    char *v;
    uint64_t hash;
    uint8_t state; /* 0=empty, 1=used, 2=tombstone */
} GraceDictSlot;

typedef struct {
    GraceDictSlot *slots;
    int64_t len;
    int64_t cap;
    int64_t used_or_tomb;
} GraceDict;

static uint64_t grace_dict_hash_str(const char *s) {
    uint64_t h = 0xcbf29ce484222325ULL;
    if (s) {
        while (*s) {
            h ^= (uint8_t)*s++;
            h *= 0x100000001b3ULL;
        }
    }
    return h ? h : 1ULL;
}

GraceDict *grace_dict_with_capacity(int64_t cap) {
    GraceDict *d = (GraceDict *)calloc(1, sizeof(GraceDict));
    if (!d) grace_trap("oom", "failed to allocate Dict");
    int64_t c = 16;
    while (c < cap * 2) c *= 2;
    d->slots = (GraceDictSlot *)calloc((size_t)c, sizeof(GraceDictSlot));
    if (!d->slots) grace_trap("oom", "failed to allocate Dict slots");
    d->cap = c;
    return d;
}

GraceDict *grace_dict_new(void) { return grace_dict_with_capacity(8); }

static void grace_dict_rehash(GraceDict *d, int64_t new_cap) {
    GraceDictSlot *ns = (GraceDictSlot *)calloc((size_t)new_cap, sizeof(GraceDictSlot));
    if (!ns) grace_trap("oom", "failed to rehash Dict");
    uint64_t mask = (uint64_t)(new_cap - 1);
    for (int64_t i = 0; i < d->cap; i++) {
        if (d->slots[i].state == 1) {
            uint64_t idx = d->slots[i].hash & mask;
            while (ns[idx].state == 1) idx = (idx + 1) & mask;
            ns[idx] = d->slots[i];
        }
    }
    free(d->slots);
    d->slots = ns;
    d->cap = new_cap;
    d->used_or_tomb = d->len;
}

void grace_dict_set(GraceDict *d, const char *k, const char *v) {
    if (!d || !k) return;
    if ((d->used_or_tomb + 1) * 10 >= d->cap * 7) {
        grace_dict_rehash(d, d->cap * 2);
    }
    uint64_t h = grace_dict_hash_str(k);
    uint64_t mask = (uint64_t)(d->cap - 1);
    uint64_t idx = h & mask;
    int64_t first_tomb = -1;
    for (;;) {
        GraceDictSlot *sl = &d->slots[idx];
        if (sl->state == 0) {
            int64_t dst = (first_tomb >= 0) ? first_tomb : (int64_t)idx;
            d->slots[dst].k = grace_dup_cstr(k);
            d->slots[dst].v = grace_dup_cstr(v);
            d->slots[dst].hash = h;
            if (d->slots[dst].state == 0) d->used_or_tomb++;
            d->slots[dst].state = 1;
            d->len++;
            return;
        }
        if (sl->state == 2 && first_tomb < 0) {
            first_tomb = (int64_t)idx;
        } else if (sl->state == 1 && sl->hash == h && strcmp(sl->k, k) == 0) {
            free(sl->v);
            sl->v = grace_dup_cstr(v);
            return;
        }
        idx = (idx + 1) & mask;
    }
}

static GraceDictSlot *grace_dict_find(GraceDict *d, const char *k) {
    if (!d || !k || d->len == 0) return NULL;
    uint64_t h = grace_dict_hash_str(k);
    uint64_t mask = (uint64_t)(d->cap - 1);
    uint64_t idx = h & mask;
    for (;;) {
        GraceDictSlot *sl = &d->slots[idx];
        if (sl->state == 0) return NULL;
        if (sl->state == 1 && sl->hash == h && strcmp(sl->k, k) == 0) return sl;
        idx = (idx + 1) & mask;
    }
}

char *grace_dict_get(GraceDict *d, const char *k) {
    GraceDictSlot *sl = grace_dict_find(d, k);
    return sl ? grace_dup_cstr(sl->v) : grace_dup_n("", 0);
}

char *grace_dict_get_or(GraceDict *d, const char *k, const char *def) {
    GraceDictSlot *sl = grace_dict_find(d, k);
    return sl ? grace_dup_cstr(sl->v) : grace_dup_cstr(def);
}

int64_t grace_dict_contains(GraceDict *d, const char *k) {
    return grace_dict_find(d, k) != NULL ? 1 : 0;
}

int64_t grace_dict_remove(GraceDict *d, const char *k) {
    GraceDictSlot *sl = grace_dict_find(d, k);
    if (!sl) return 0;
    free(sl->k); sl->k = NULL;
    free(sl->v); sl->v = NULL;
    sl->state = 2;
    d->len--;
    return 1;
}

int64_t grace_dict_len(GraceDict *d) { return d ? d->len : 0; }

GraceStrVec *grace_dict_keys(GraceDict *d) {
    GraceStrVec *v = grace_strvec_with_capacity(d && d->len > 4 ? d->len : 4);
    if (!d) return v;
    for (int64_t i = 0; i < d->cap; i++) {
        if (d->slots[i].state == 1) grace_strvec_push(v, d->slots[i].k);
    }
    grace_strvec_sort(v);
    return v;
}

void grace_dict_clear(GraceDict *d) {
    if (!d) return;
    for (int64_t i = 0; i < d->cap; i++) {
        if (d->slots[i].state == 1) {
            free(d->slots[i].k);
            free(d->slots[i].v);
        }
        d->slots[i].k = NULL;
        d->slots[i].v = NULL;
        d->slots[i].state = 0;
    }
    d->len = 0;
    d->used_or_tomb = 0;
}

void grace_dict_free(GraceDict *d) {
    if (!d) return;
    grace_dict_clear(d);
    free(d->slots);
    free(d);
}

/* ---------- Extra FS & Sys Helpers (`std.fs`, `std.sys`) ---------- */

int64_t grace_fs_append_text(const char *path, const char *content) {
    if (!path) return 0;
    if (!content) content = "";
    FILE *f = fopen(path, "ab");
    if (!f) return 0;
    size_t n = strlen(content);
    size_t w = fwrite(content, 1, n, f);
    fclose(f);
    return w == n ? 1 : 0;
}

static void grace_walk_rec(const char *dir, GraceStrVec *out, int depth) {
    if (depth > 64) return;
    DIR *d = opendir(dir);
    if (!d) return;
    struct dirent *ent;
    while ((ent = readdir(d)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) continue;
        char *sub = grace_fs_path_join(dir, ent->d_name);
        struct stat st;
        if (lstat(sub, &st) == 0) {
            if (S_ISDIR(st.st_mode)) {
                grace_walk_rec(sub, out, depth + 1);
            } else if (S_ISREG(st.st_mode)) {
                grace_strvec_push(out, sub);
            }
        }
        free(sub);
    }
    closedir(d);
}

GraceStrVec *grace_fs_walk_dir(const char *root) {
    GraceStrVec *v = grace_strvec_new();
    if (!root || !root[0]) return v;
    struct stat st;
    if (stat(root, &st) == 0 && S_ISREG(st.st_mode)) {
        grace_strvec_push(v, root);
        return v;
    }
    grace_walk_rec(root, v, 0);
    grace_strvec_sort(v);
    return v;
}

GraceStrVec *grace_fs_read_lines(const char *path) {
    char *txt = grace_fs_read_text(path);
    GraceStrVec *v = grace_str_lines(txt);
    free(txt);
    return v;
}

char *grace_fs_abs_path(const char *path) {
    if (!path || !path[0]) return grace_sys_cwd();
    char resolved[PATH_MAX];
    if (realpath(path, resolved)) return grace_dup_cstr(resolved);
    if (path[0] == '/') return grace_dup_cstr(path);
    char *cwd = grace_sys_cwd();
    char *joined = grace_fs_path_join(cwd, path);
    free(cwd);
    return joined;
}

static int grace_glob_match_rec(const char *p, const char *t) {
    while (*p) {
        if (p[0] == '*' && p[1] == '*') {
            while (p[0] == '*') p++;
            if (p[0] == '/') p++;
            if (!*p) return 1;
            for (const char *q = t; ; q++) {
                if (grace_glob_match_rec(p, q)) return 1;
                if (!*q) break;
            }
            return 0;
        }
        if (*p == '*') {
            p++;
            for (const char *q = t; ; q++) {
                if (grace_glob_match_rec(p, q)) return 1;
                if (!*q || *q == '/') break;
            }
            return 0;
        }
        if (*p == '?') {
            if (!*t || *t == '/') return 0;
            p++; t++;
            continue;
        }
        if (*p == '[') {
            if (!*t) return 0;
            p++;
            int neg = 0;
            if (*p == '!' || *p == '^') { neg = 1; p++; }
            int matched = 0;
            while (*p && *p != ']') {
                if (p[1] == '-' && p[2] && p[2] != ']') {
                    if ((unsigned char)*t >= (unsigned char)p[0] && (unsigned char)*t <= (unsigned char)p[2]) matched = 1;
                    p += 3;
                } else {
                    if (*t == *p) matched = 1;
                    p++;
                }
            }
            if (*p == ']') p++;
            if (neg) matched = !matched;
            if (!matched) return 0;
            t++;
            continue;
        }
        if (*p != *t) return 0;
        p++; t++;
    }
    return *t == '\0';
}

int64_t grace_fs_glob_match(const char *pattern, const char *text) {
    if (!pattern || !text) return 0;
    return grace_glob_match_rec(pattern, text) ? 1 : 0;
}

int64_t grace_sys_set_env(const char *k, const char *v) {
    if (!k || !k[0]) return 0;
    return setenv(k, v ? v : "", 1) == 0 ? 1 : 0;
}

int64_t grace_sys_unset_env(const char *k) {
    if (!k || !k[0]) return 0;
    return unsetenv(k) == 0 ? 1 : 0;
}

int64_t grace_sys_chdir(const char *dir) {
    if (!dir || !dir[0]) return 0;
    return chdir(dir) == 0 ? 1 : 0;
}

char *grace_sys_read_stdin_all(void) {
    GraceStrBuilder *sb = grace_sb_with_capacity(4096);
    char buf[4096];
    for (;;) {
        size_t n = fread(buf, 1, sizeof(buf), stdin);
        if (n > 0) grace_sb_push_mem(sb, buf, n);
        if (n < sizeof(buf)) break;
    }
    g_stdin_eof = 1;
    return grace_html_into_str(sb);
}

char *grace_sys_home_dir(void) {
    const char *h = getenv("HOME");
    return (h && h[0]) ? grace_dup_cstr(h) : grace_dup_n("", 0);
}

/* ---------- POSIX Extended Regular Expressions (`std.regex`) ---------- */

typedef struct {
    regex_t re;
    int valid;
    char *pattern;
} GraceRegex;

GraceRegex *grace_regex_compile(const char *pattern) {
    GraceRegex *r = (GraceRegex *)calloc(1, sizeof(GraceRegex));
    if (!r) grace_trap("oom", "failed to allocate Regex");
    if (!pattern) return r;
    r->pattern = grace_dup_cstr(pattern);
    if (regcomp(&r->re, pattern, REG_EXTENDED) == 0) {
        r->valid = 1;
    }
    return r;
}

int64_t grace_regex_is_valid(GraceRegex *r) { return (r && r->valid) ? 1 : 0; }

int64_t grace_regex_is_match(GraceRegex *r, const char *s) {
    if (!r || !r->valid || !s) return 0;
    return regexec(&r->re, s, 0, NULL, 0) == 0 ? 1 : 0;
}

char *grace_regex_find(GraceRegex *r, const char *s) {
    if (!r || !r->valid || !s) return grace_dup_n("", 0);
    regmatch_t m[1];
    if (regexec(&r->re, s, 1, m, 0) != 0 || m[0].rm_so < 0) return grace_dup_n("", 0);
    return grace_dup_n(s + m[0].rm_so, (size_t)(m[0].rm_eo - m[0].rm_so));
}

int64_t grace_regex_find_start(GraceRegex *r, const char *s) {
    if (!r || !r->valid || !s) return -1;
    regmatch_t m[1];
    if (regexec(&r->re, s, 1, m, 0) != 0 || m[0].rm_so < 0) return -1;
    return (int64_t)m[0].rm_so;
}

int64_t grace_regex_find_end(GraceRegex *r, const char *s) {
    if (!r || !r->valid || !s) return -1;
    regmatch_t m[1];
    if (regexec(&r->re, s, 1, m, 0) != 0 || m[0].rm_eo < 0) return -1;
    return (int64_t)m[0].rm_eo;
}

char *grace_regex_group(GraceRegex *r, const char *s, int64_t idx) {
    if (!r || !r->valid || !s || idx < 0 || idx >= 16) return grace_dup_n("", 0);
    regmatch_t m[16];
    for (int i = 0; i < 16; i++) { m[i].rm_so = -1; m[i].rm_eo = -1; }
    if (regexec(&r->re, s, 16, m, 0) != 0) return grace_dup_n("", 0);
    if (m[idx].rm_so < 0 || m[idx].rm_eo < m[idx].rm_so) return grace_dup_n("", 0);
    return grace_dup_n(s + m[idx].rm_so, (size_t)(m[idx].rm_eo - m[idx].rm_so));
}

GraceStrVec *grace_regex_find_all(GraceRegex *r, const char *s) {
    GraceStrVec *v = grace_strvec_new();
    if (!r || !r->valid || !s) return v;
    const char *p = s;
    int flags = 0;
    while (*p) {
        regmatch_t m[1];
        if (regexec(&r->re, p, 1, m, flags) != 0 || m[0].rm_so < 0) break;
        size_t mlen = (size_t)(m[0].rm_eo - m[0].rm_so);
        char *hit = grace_dup_n(p + m[0].rm_so, mlen);
        grace_strvec_push(v, hit);
        free(hit);
        if (m[0].rm_eo == 0) {
            if (!*p) break;
            p++;
        } else {
            p += m[0].rm_eo;
        }
        flags = REG_NOTBOL;
    }
    return v;
}

char *grace_regex_replace_all(GraceRegex *r, const char *s, const char *repl) {
    if (!s) return grace_dup_n("", 0);
    if (!r || !r->valid) return grace_dup_cstr(s);
    if (!repl) repl = "";
    size_t rlen = strlen(repl);
    GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)strlen(s) + 32);
    const char *p = s;
    int flags = 0;
    while (*p) {
        regmatch_t m[1];
        if (regexec(&r->re, p, 1, m, flags) != 0 || m[0].rm_so < 0) {
            grace_sb_push_str(sb, p);
            break;
        }
        if (m[0].rm_so > 0) grace_sb_push_mem(sb, p, (size_t)m[0].rm_so);
        if (rlen > 0) grace_sb_push_mem(sb, repl, rlen);
        if (m[0].rm_eo == 0) {
            grace_sb_push_byte(sb, (unsigned char)*p);
            p++;
        } else {
            p += m[0].rm_eo;
        }
        flags = REG_NOTBOL;
    }
    return grace_html_into_str(sb);
}

void grace_regex_free(GraceRegex *r) {
    if (!r) return;
    if (r->valid) regfree(&r->re);
    free(r->pattern);
    free(r);
}

int64_t grace_re_is_match(const char *pat, const char *s) {
    GraceRegex *r = grace_regex_compile(pat);
    int64_t ok = grace_regex_is_match(r, s);
    grace_regex_free(r);
    return ok;
}

char *grace_re_find(const char *pat, const char *s) {
    GraceRegex *r = grace_regex_compile(pat);
    char *out = grace_regex_find(r, s);
    grace_regex_free(r);
    return out;
}

char *grace_re_replace_all(const char *pat, const char *s, const char *repl) {
    GraceRegex *r = grace_regex_compile(pat);
    char *out = grace_regex_replace_all(r, s, repl);
    grace_regex_free(r);
    return out;
}

/* ---------- CLI Argument Parser & ANSI/TTY Helpers (`std.cli`) ---------- */

typedef struct {
    char *long_name;
    char short_ch;
    int takes_val;
    char *def_val;
    char *help;
    int is_set;
    char *val;
} GraceCliSpec;

typedef struct {
    char *name;
    char *version;
    char *desc;
    GraceCliSpec *specs;
    size_t slen, scap;
    GraceStrVec *positionals;
    int wants_help;
    int wants_version;
} GraceCli;

GraceCli *grace_cli_new(const char *name, const char *version, const char *desc) {
    GraceCli *c = (GraceCli *)calloc(1, sizeof(GraceCli));
    if (!c) grace_trap("oom", "failed to allocate Cli");
    c->name = grace_dup_cstr(name ? name : "app");
    c->version = grace_dup_cstr(version ? version : "0.1.0");
    c->desc = grace_dup_cstr(desc ? desc : "");
    c->positionals = grace_strvec_new();
    return c;
}

static void grace_cli_add_spec(GraceCli *c, const char *long_name, const char *short_name, int takes_val, const char *def_val, const char *help) {
    if (!c || !long_name || !long_name[0]) return;
    if (c->slen >= c->scap) {
        size_t nc = c->scap ? c->scap * 2 : 16;
        c->specs = (GraceCliSpec *)realloc(c->specs, nc * sizeof(GraceCliSpec));
        c->scap = nc;
    }
    GraceCliSpec *sp = &c->specs[c->slen++];
    memset(sp, 0, sizeof(*sp));
    sp->long_name = grace_dup_cstr(long_name);
    sp->short_ch = (short_name && short_name[0]) ? short_name[0] : '\0';
    sp->takes_val = takes_val;
    sp->def_val = grace_dup_cstr(def_val ? def_val : "");
    sp->help = grace_dup_cstr(help ? help : "");
    sp->val = grace_dup_cstr(sp->def_val);
}

void grace_cli_flag(GraceCli *c, const char *long_name, const char *short_name, const char *help) {
    grace_cli_add_spec(c, long_name, short_name, 0, "", help);
}

void grace_cli_opt(GraceCli *c, const char *long_name, const char *short_name, const char *def_val, const char *help) {
    grace_cli_add_spec(c, long_name, short_name, 1, def_val, help);
}

static GraceCliSpec *grace_cli_find_long(GraceCli *c, const char *name, size_t nlen) {
    for (size_t i = 0; i < c->slen; i++) {
        if (strlen(c->specs[i].long_name) == nlen && memcmp(c->specs[i].long_name, name, nlen) == 0) {
            return &c->specs[i];
        }
    }
    return NULL;
}

static GraceCliSpec *grace_cli_find_short(GraceCli *c, char ch) {
    if (!ch) return NULL;
    for (size_t i = 0; i < c->slen; i++) {
        if (c->specs[i].short_ch == ch) return &c->specs[i];
    }
    return NULL;
}

static void grace_cli_parse_slice(GraceCli *c, int argc, char **argv, int start_idx) {
    if (!c) return;
    grace_strvec_clear(c->positionals);
    c->wants_help = 0;
    c->wants_version = 0;
    for (size_t i = 0; i < c->slen; i++) {
        c->specs[i].is_set = 0;
        free(c->specs[i].val);
        c->specs[i].val = grace_dup_cstr(c->specs[i].def_val);
    }
    int end_flags = 0;
    for (int i = start_idx; i < argc; i++) {
        const char *arg = argv[i];
        if (!arg) continue;
        if (end_flags) {
            grace_strvec_push(c->positionals, arg);
            continue;
        }
        if (strcmp(arg, "--") == 0) {
            end_flags = 1;
            continue;
        }
        if (strcmp(arg, "-h") == 0 || strcmp(arg, "--help") == 0) {
            c->wants_help = 1;
            continue;
        }
        if (strcmp(arg, "-V") == 0 || strcmp(arg, "--version") == 0) {
            c->wants_version = 1;
            continue;
        }
        if (arg[0] == '-' && arg[1] == '-') {
            const char *nm = arg + 2;
            const char *eq = strchr(nm, '=');
            size_t nlen = eq ? (size_t)(eq - nm) : strlen(nm);
            GraceCliSpec *sp = grace_cli_find_long(c, nm, nlen);
            if (sp) {
                sp->is_set = 1;
                if (sp->takes_val) {
                    if (eq) {
                        free(sp->val);
                        sp->val = grace_dup_cstr(eq + 1);
                    } else if (i + 1 < argc) {
                        free(sp->val);
                        sp->val = grace_dup_cstr(argv[++i]);
                    }
                }
            }
            continue;
        }
        if (arg[0] == '-' && arg[1] != '\0') {
            for (size_t k = 1; arg[k]; k++) {
                GraceCliSpec *sp = grace_cli_find_short(c, arg[k]);
                if (!sp) continue;
                sp->is_set = 1;
                if (sp->takes_val) {
                    if (arg[k + 1] != '\0') {
                        free(sp->val);
                        sp->val = grace_dup_cstr(arg + k + 1);
                    } else if (i + 1 < argc) {
                        free(sp->val);
                        sp->val = grace_dup_cstr(argv[++i]);
                    }
                    break;
                }
            }
            continue;
        }
        grace_strvec_push(c->positionals, arg);
    }
}

int64_t grace_cli_parse(GraceCli *c) {
    if (!c) return 0;
    grace_cli_parse_slice(c, g_grace_argc, g_grace_argv, 1);
    return 1;
}

int64_t grace_cli_parse_args(GraceCli *c, GraceStrVec *args) {
    if (!c || !args) return 0;
    grace_cli_parse_slice(c, (int)args->len, args->data, 0);
    return 1;
}

int64_t grace_cli_has(GraceCli *c, const char *name) {
    if (!c || !name) return 0;
    GraceCliSpec *sp = grace_cli_find_long(c, name, strlen(name));
    return (sp && sp->is_set) ? 1 : 0;
}

char *grace_cli_get(GraceCli *c, const char *name) {
    if (!c || !name) return grace_dup_n("", 0);
    GraceCliSpec *sp = grace_cli_find_long(c, name, strlen(name));
    return sp ? grace_dup_cstr(sp->val) : grace_dup_n("", 0);
}

int64_t grace_cli_get_i64(GraceCli *c, const char *name, int64_t def) {
    if (!c || !name) return def;
    GraceCliSpec *sp = grace_cli_find_long(c, name, strlen(name));
    if (!sp || !sp->val || !sp->val[0]) return def;
    char *end = NULL;
    long long v = strtoll(sp->val, &end, 10);
    return (end == sp->val) ? def : (int64_t)v;
}

int64_t grace_cli_pos_count(GraceCli *c) {
    return (c && c->positionals) ? c->positionals->len : 0;
}

char *grace_cli_pos(GraceCli *c, int64_t idx) {
    return (c && c->positionals) ? grace_strvec_get(c->positionals, idx) : grace_dup_n("", 0);
}

char *grace_cli_subcommand(GraceCli *c) {
    return grace_cli_pos(c, 0);
}

int64_t grace_cli_wants_help(GraceCli *c)    { return (c && c->wants_help) ? 1 : 0; }
int64_t grace_cli_wants_version(GraceCli *c) { return (c && c->wants_version) ? 1 : 0; }

char *grace_cli_help_text(GraceCli *c) {
    if (!c) return grace_dup_n("", 0);
    GraceStrBuilder *sb = grace_sb_with_capacity(512);
    grace_sb_push_str(sb, c->name);
    grace_sb_push_byte(sb, ' ');
    grace_sb_push_str(sb, c->version);
    grace_sb_push_byte(sb, '\n');
    if (c->desc && c->desc[0]) {
        grace_sb_push_str(sb, c->desc);
        grace_sb_push_byte(sb, '\n');
    }
    grace_sb_push_str(sb, "\nUSAGE:\n  ");
    grace_sb_push_str(sb, c->name);
    grace_sb_push_str(sb, " [OPTIONS] [ARGS...]\n\nOPTIONS:\n");
    for (size_t i = 0; i < c->slen; i++) {
        GraceCliSpec *sp = &c->specs[i];
        grace_sb_push_str(sb, "  ");
        if (sp->short_ch) {
            grace_sb_push_byte(sb, '-');
            grace_sb_push_byte(sb, sp->short_ch);
            grace_sb_push_str(sb, ", ");
        } else {
            grace_sb_push_str(sb, "    ");
        }
        grace_sb_push_str(sb, "--");
        grace_sb_push_str(sb, sp->long_name);
        if (sp->takes_val) grace_sb_push_str(sb, " <VAL>");
        grace_sb_push_str(sb, "    ");
        grace_sb_push_str(sb, sp->help);
        if (sp->takes_val && sp->def_val && sp->def_val[0]) {
            grace_sb_push_str(sb, " [default: ");
            grace_sb_push_str(sb, sp->def_val);
            grace_sb_push_byte(sb, ']');
        }
        grace_sb_push_byte(sb, '\n');
    }
    grace_sb_push_str(sb, "  -h, --help      Print help information\n");
    grace_sb_push_str(sb, "  -V, --version   Print version information\n");
    return grace_html_into_str(sb);
}

void grace_cli_free(GraceCli *c) {
    if (!c) return;
    free(c->name);
    free(c->version);
    free(c->desc);
    for (size_t i = 0; i < c->slen; i++) {
        free(c->specs[i].long_name);
        free(c->specs[i].def_val);
        free(c->specs[i].help);
        free(c->specs[i].val);
    }
    free(c->specs);
    grace_strvec_free(c->positionals);
    free(c);
}

int64_t grace_term_is_tty(void) {
    return isatty(STDOUT_FILENO) ? 1 : 0;
}

int64_t grace_term_width(void) {
    struct winsize ws;
    if (ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0 && ws.ws_col > 0) {
        return (int64_t)ws.ws_col;
    }
    return 80;
}

int64_t grace_term_color_enabled(void) {
    const char *nc = getenv("NO_COLOR");
    if (nc && nc[0]) return 0;
    const char *fc = getenv("FORCE_COLOR");
    if (fc && fc[0] && strcmp(fc, "0") != 0) return 1;
    return isatty(STDOUT_FILENO) ? 1 : 0;
}

char *grace_ansi_wrap(const char *code, const char *text) {
    if (!text) text = "";
    if (!code || !code[0] || !grace_term_color_enabled()) return grace_dup_cstr(text);
    GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)strlen(text) + 24);
    grace_sb_push_mem(sb, "\x1b[", 2);
    grace_sb_push_str(sb, code);
    grace_sb_push_byte(sb, 'm');
    grace_sb_push_str(sb, text);
    grace_sb_push_mem(sb, "\x1b[0m", 4);
    return grace_html_into_str(sb);
}

char *grace_ansi_strip(const char *s) {
    if (!s) return grace_dup_n("", 0);
    GraceStrBuilder *sb = grace_sb_with_capacity((int64_t)strlen(s) + 1);
    for (size_t i = 0; s[i]; ) {
        if ((unsigned char)s[i] == 0x1b && s[i + 1] == '[') {
            i += 2;
            while (s[i] && !((s[i] >= 'A' && s[i] <= 'Z') || (s[i] >= 'a' && s[i] <= 'z'))) i++;
            if (s[i]) i++;
        } else {
            grace_sb_push_byte(sb, (unsigned char)s[i++]);
        }
    }
    return grace_html_into_str(sb);
}

char *grace_cli_prompt(const char *label) {
    if (label && label[0]) { fputs(label, stdout); fflush(stdout); }
    return grace_sys_read_stdin_line();
}

int64_t grace_cli_confirm(const char *label, int64_t def_yes) {
    if (label && label[0]) {
        fprintf(stdout, "%s %s ", label, def_yes ? "[Y/n]" : "[y/N]");
        fflush(stdout);
    }
    char *line = grace_sys_read_stdin_line();
    int64_t res = def_yes ? 1 : 0;
    if (line && line[0]) {
        char c = line[0];
        if (c == 'y' || c == 'Y') res = 1;
        else if (c == 'n' || c == 'N') res = 0;
    }
    free(line);
    return res;
}
