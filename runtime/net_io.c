/* ============================================================================
 * Grace Zero-Dependency Async Networking & OS Reactor (`std.net`, `std.http`)
 * ============================================================================
 * - Zero external dependencies across all 8 targets (glibc, musl, ARM64, macOS, Windows)
 * - Linux:   Self-contained raw-syscall `io_uring` (auto-probed, batched SQEs/CQEs)
 *            with seamless automatic fallback to edge-triggered `epoll` (`EPOLLET`)
 * - macOS:   Native edge-triggered `kqueue` (`EV_CLEAR` + `EVFILT_USER` wake)
 * - Windows: Non-blocking `WSAPoll` reactor (`-lws2_32` only)
 * - Non-blocking `TcpListener` (`SO_REUSEADDR`/`SO_REUSEPORT`), `TcpStream` (`TCP_NODELAY`)
 * - Zero-copy `Bytes` socket I/O & OS Root CA store loader (Linux/macOS/Windows)
 */

#include <ctype.h>
#include <errno.h>

#if defined(__wasm__)
typedef int grace_sock_t;
#define GRACE_INVALID_SOCK (-1)
static inline int grace_sock_valid(grace_sock_t s) { return s >= 0; }
static inline void grace_sock_close(grace_sock_t s) { (void)s; }
static inline void grace_sock_shutdown(grace_sock_t s) { (void)s; }
static inline void grace_net_init(void) {}
static inline void grace_sock_set_timeout_ms(grace_sock_t s, int ms) { (void)s; (void)ms; }
static inline void grace_sock_set_timeout_sec(grace_sock_t s, int sec) { (void)s; (void)sec; }
static inline int grace_sock_set_nonblocking_raw(grace_sock_t s, int nb) { (void)s; (void)nb; return -1; }
static inline void grace_sock_set_nodelay_raw(grace_sock_t s, int on) { (void)s; (void)on; }
static inline int grace_sock_would_block(void) { return 0; }

#define GRACE_NET_READABLE   1
#define GRACE_NET_WRITABLE   2
#define GRACE_NET_HUP        4
#define GRACE_NET_ERROR      8
#define GRACE_NET_URING_SEND 16
#define GRACE_NET_URING_RECV 32

typedef struct GraceEventLoop { int unused; } GraceEventLoop;
GraceEventLoop *grace_evloop_with_backend(const char *backend) {
    (void)backend;
    return (GraceEventLoop *)calloc(1, sizeof(GraceEventLoop));
}
GraceEventLoop *grace_evloop_new(void) { return grace_evloop_with_backend("wasm"); }
char *grace_evloop_backend(GraceEventLoop *el) { (void)el; return grace_str_dup("wasm"); }
int64_t grace_evloop_add(GraceEventLoop *el, int64_t fd, int64_t ev, int64_t tok) { (void)el; (void)fd; (void)ev; (void)tok; return 0; }
int64_t grace_evloop_mod(GraceEventLoop *el, int64_t fd, int64_t ev, int64_t tok) { (void)el; (void)fd; (void)ev; (void)tok; return 0; }
int64_t grace_evloop_del(GraceEventLoop *el, int64_t fd) { (void)el; (void)fd; return 0; }
void grace_evloop_wake(GraceEventLoop *el) { (void)el; }
int64_t grace_evloop_poll(GraceEventLoop *el, GraceVec *toks, GraceVec *evs, int64_t max_ev, int64_t timeout_ms) {
    (void)el; (void)toks; (void)evs; (void)max_ev; (void)timeout_ms; return 0;
}
void grace_evloop_free(GraceEventLoop *el) { free(el); }
int64_t grace_net_tcp_connect_raw(const char *host, int64_t port, int64_t timeout_ms) { (void)host; (void)port; (void)timeout_ms; return -1; }
int64_t grace_net_tcp_listen_raw(const char *host, int64_t port, int64_t reuseport) { (void)host; (void)port; (void)reuseport; return -1; }
int64_t grace_net_sock_bound_port(int64_t fd) { (void)fd; return 0; }
int64_t grace_net_tcp_accept_raw(int64_t lfd, int64_t nb) { (void)lfd; (void)nb; return -1; }
int64_t grace_net_fd_set_nonblocking(int64_t fd, int64_t nb) { (void)fd; (void)nb; return 0; }
void grace_net_fd_set_nodelay(int64_t fd, int64_t on) { (void)fd; (void)on; }
void grace_net_fd_set_timeout_ms(int64_t fd, int64_t ms) { (void)fd; (void)ms; }
void grace_net_fd_close(int64_t fd) { (void)fd; }
int64_t grace_net_fd_read_into(int64_t fd, GraceBytes *buf, int64_t max_bytes) { (void)fd; (void)buf; (void)max_bytes; return -1; }
int64_t grace_net_fd_write_slice(int64_t fd, GraceBytes *buf, int64_t off, int64_t len) { (void)fd; (void)buf; (void)off; (void)len; return -1; }
int64_t grace_net_fd_write_all(int64_t fd, GraceBytes *buf, int64_t off, int64_t len) { (void)fd; (void)buf; (void)off; (void)len; return -1; }
char *grace_net_system_ca_pem(void) { return grace_str_dup(""); }
#else
#include <signal.h>

#ifndef _WIN32
#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/uio.h>
#if defined(__linux__)
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/syscall.h>
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
#include <sys/event.h>
#endif
typedef int grace_sock_t;
#define GRACE_INVALID_SOCK (-1)
static inline int grace_sock_valid(grace_sock_t s) { return s >= 0; }
static inline void grace_sock_close(grace_sock_t s) { if (s >= 0) close(s); }
static inline void grace_sock_shutdown(grace_sock_t s) { if (s >= 0) shutdown(s, SHUT_RDWR); }
static inline void grace_net_init(void) {
    static _Atomic int inited = 0;
    if (atomic_exchange_explicit(&inited, 1, memory_order_relaxed) == 0) {
        signal(SIGPIPE, SIG_IGN);
    }
}
static inline void grace_sock_set_timeout_ms(grace_sock_t s, int ms) {
    struct timeval tv;
    tv.tv_sec = ms / 1000;
    tv.tv_usec = (ms % 1000) * 1000;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
}
static inline void grace_sock_set_timeout_sec(grace_sock_t s, int sec) {
    grace_sock_set_timeout_ms(s, sec * 1000);
}
static inline int grace_sock_set_nonblocking_raw(grace_sock_t s, int nb) {
    int flags = fcntl(s, F_GETFL, 0);
    if (flags < 0) return -1;
    if (nb) flags |= O_NONBLOCK;
    else flags &= ~O_NONBLOCK;
    return fcntl(s, F_SETFL, flags);
}
static inline void grace_sock_set_nodelay_raw(grace_sock_t s, int on) {
    int v = on ? 1 : 0;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &v, sizeof(v));
#ifdef SO_NOSIGPIPE
    int sp = 1;
    setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &sp, sizeof(sp));
#endif
}
static inline int grace_sock_would_block(void) {
    return errno == EAGAIN || errno == EWOULDBLOCK;
}
#else
typedef SOCKET grace_sock_t;
#define GRACE_INVALID_SOCK INVALID_SOCKET
static inline int grace_sock_valid(grace_sock_t s) { return s != INVALID_SOCKET; }
static inline void grace_sock_close(grace_sock_t s) { if (s != INVALID_SOCKET) closesocket(s); }
static inline void grace_sock_shutdown(grace_sock_t s) { if (s != INVALID_SOCKET) shutdown(s, SD_BOTH); }
static atomic_int g_grace_wsa_inited = 0;
static inline void grace_net_init(void) {
    if (atomic_exchange(&g_grace_wsa_inited, 1) == 0) {
        WSADATA wsa;
        (void)WSAStartup(MAKEWORD(2, 2), &wsa);
    }
}
static inline void grace_sock_set_timeout_ms(grace_sock_t s, int ms) {
    DWORD d = (DWORD)(ms > 0 ? ms : 0);
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&d, (int)sizeof(d));
    setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, (const char *)&d, (int)sizeof(d));
}
static inline void grace_sock_set_timeout_sec(grace_sock_t s, int sec) {
    grace_sock_set_timeout_ms(s, sec * 1000);
}
static inline int grace_sock_set_nonblocking_raw(grace_sock_t s, int nb) {
    u_long mode = nb ? 1UL : 0UL;
    return ioctlsocket(s, FIONBIO, &mode);
}
static inline void grace_sock_set_nodelay_raw(grace_sock_t s, int on) {
    BOOL v = on ? TRUE : FALSE;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (const char *)&v, (int)sizeof(v));
}
static inline int grace_sock_would_block(void) {
    int e = WSAGetLastError();
    return e == WSAEWOULDBLOCK || e == WSAEINPROGRESS;
}
#endif

#ifndef MSG_NOSIGNAL
#define MSG_NOSIGNAL 0
#endif

/* Event bitmasks shared between `runtime/net_io.c`, `runtime/web_http.c`, and `std/net.grace` */
#define GRACE_NET_READABLE   1
#define GRACE_NET_WRITABLE   2
#define GRACE_NET_HUP        4
#define GRACE_NET_ERROR      8
#define GRACE_NET_URING_SEND 16
#define GRACE_NET_URING_RECV 32

/* ============================================================================
 * OS-Native Async Event Loop (`io_uring` / `epoll` / `kqueue` / `WSAPoll`)
 * ============================================================================ */

#if defined(__linux__)

/* Minimal self-contained Linux io_uring UAPI (zero liburing / kernel header dependency!) */
#ifndef GRACE_NR_IO_URING_SETUP
#define GRACE_NR_IO_URING_SETUP    425
#define GRACE_NR_IO_URING_ENTER    426
#define GRACE_NR_IO_URING_REGISTER 427
#endif

#define GRACE_IORING_OFF_SQ_RING          0ULL
#define GRACE_IORING_OFF_CQ_RING          0x8000000ULL
#define GRACE_IORING_OFF_SQES             0x10000000ULL
#define GRACE_IORING_SETUP_R_DISABLED     (1u << 6)
#define GRACE_IORING_SETUP_COOP_TASKRUN   (1u << 8)
#define GRACE_IORING_SETUP_SINGLE_ISSUER  (1u << 12)
#define GRACE_IORING_SETUP_DEFER_TASKRUN  (1u << 13)
#define GRACE_IORING_REGISTER_ENABLE_RINGS 12u
#define GRACE_IORING_ENTER_GETEVENTS      1u
#define GRACE_IORING_ENTER_EXT_ARG        (1u << 3)
#define GRACE_IORING_FEAT_EXT_ARG         (1u << 8)
#define GRACE_IORING_OP_POLL_ADD          6u
#define GRACE_IORING_OP_POLL_REMOVE       7u
#define GRACE_IORING_OP_TIMEOUT           11u
#define GRACE_IORING_OP_ASYNC_CANCEL      14u
#define GRACE_IORING_OP_SEND              26u
#define GRACE_IORING_OP_RECV              27u
#define GRACE_IORING_POLL_ADD_MULTI       (1u << 0)
#define GRACE_IORING_CQE_F_MORE           (1u << 1)

typedef struct {
    uint64_t sigmask;
    uint32_t sigmask_sz;
    uint32_t pad;
    uint64_t ts;
} grace_io_uring_getevents_arg;

typedef struct {
    uint32_t head, tail, ring_mask, ring_entries, flags, dropped, array, resv1;
    uint64_t user_addr;
} grace_io_sqring_offsets;

typedef struct {
    uint32_t head, tail, ring_mask, ring_entries, overflow, cqes, flags, resv1;
    uint64_t user_addr;
} grace_io_cqring_offsets;

typedef struct {
    uint32_t sq_entries;
    uint32_t cq_entries;
    uint32_t flags;
    uint32_t sq_thread_cpu;
    uint32_t sq_thread_idle;
    uint32_t features;
    uint32_t wq_fd;
    uint32_t resv[3];
    grace_io_sqring_offsets sq_off;
    grace_io_cqring_offsets cq_off;
} grace_io_uring_params;

typedef struct {
    uint8_t  opcode;
    uint8_t  flags;
    uint16_t ioprio;
    int32_t  fd;
    uint64_t off;
    uint64_t addr;
    uint32_t len;
    uint32_t poll32_events;
    uint64_t user_data;
    uint16_t buf_index;
    uint16_t personality;
    int32_t  splice_fd_in;
    uint64_t pad2[2];
} grace_io_uring_sqe;

typedef struct {
    uint64_t user_data;
    int32_t  res;
    uint32_t flags;
} grace_io_uring_cqe;

typedef struct {
    int64_t tv_sec;
    int64_t tv_nsec;
} grace_kernel_ts;

typedef struct {
    int64_t  token;
    uint32_t gen;       /* generation counter to ignore stale CQEs */
    uint8_t  mask;      /* GRACE_NET_* bitmask */
    uint8_t  active;
    uint8_t  armed;
    uint8_t  _pad;
} grace_uring_fd_entry;

#endif /* __linux__ */

#if defined(_WIN32)
typedef struct {
    grace_sock_t fd;
    int64_t      token;
    int          mask;
} grace_wsapoll_entry;
#endif

typedef struct GraceEventLoop {
    int backend_kind; /* 1=io_uring, 2=epoll, 3=kqueue, 4=wsapoll */
#if defined(__linux__)
    int wake_fd;
    /* epoll state */
    int ep_fd;
    struct epoll_event *ep_events;
    int ep_cap;
    /* io_uring state */
    int ring_fd;
    void *sq_ring_ptr;
    size_t sq_ring_sz;
    void *cq_ring_ptr;
    size_t cq_ring_sz;
    grace_io_uring_sqe *sqes;
    size_t sqes_sz;
    uint32_t *sq_head, *sq_tail, *sq_mask, *sq_array;
    uint32_t *cq_head, *cq_tail, *cq_mask;
    grace_io_uring_cqe *cqes;
    uint32_t sq_pending;
    grace_uring_fd_entry *fd_tab;
    int fd_cap;
    int *rearm_fds;
    int rearm_len;
    int rearm_cap;
    int wake_armed;
    uint32_t uring_features;
    uint32_t uring_ka_sends;
    uint8_t uring_multishot;
    uint8_t uring_disabled;
    grace_kernel_ts timeout_ts;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
    int kq_fd;
    struct kevent *kq_events;
    int kq_cap;
#elif defined(_WIN32)
    grace_wsapoll_entry *entries;
    int len;
    int cap;
    grace_sock_t wake_r;
    grace_sock_t wake_w;
    struct pollfd *pfds;
    int pfds_cap;
#endif
} GraceEventLoop;

#if defined(__linux__)

static inline uint32_t grace_uring_poll_mask(int ev) {
    uint32_t p = POLLERR | POLLHUP | POLLRDHUP;
    if (ev & GRACE_NET_READABLE) p |= POLLIN;
    if (ev & GRACE_NET_WRITABLE) p |= POLLOUT;
    return p;
}

/* Encode (fd, gen) in upper/lower 32 bits of io_uring user_data; bit 63 = special tag */
#define GRACE_URING_UD_WAKE     (0x8000000000000001ULL)
#define GRACE_URING_UD_TIMEOUT  (0x8000000000000002ULL)
#define GRACE_URING_UD_REMOVE   (0x8000000000000003ULL)
#define GRACE_URING_UD_CANCEL   (0x8000000000000004ULL)
#define GRACE_URING_UD_TAG_MASK (0xF000000000000000ULL)
#define GRACE_URING_UD_SEND_TAG (0xC000000000000000ULL)
#define GRACE_URING_UD_RECV_TAG (0xA000000000000000ULL)

static inline uint64_t grace_uring_make_ud(int fd, uint32_t gen) {
    return (((uint64_t)(gen & 0x7FFFFFFFu)) << 32) | (uint32_t)fd;
}

static void grace_uring_ensure_fd(GraceEventLoop *el, int fd) {
    if (fd < el->fd_cap) return;
    int ncap = el->fd_cap ? el->fd_cap : 256;
    while (ncap <= fd) ncap = (ncap < 4096) ? (ncap * 2) : (ncap + 4096);
    el->fd_tab = (grace_uring_fd_entry *)realloc(el->fd_tab, (size_t)ncap * sizeof(grace_uring_fd_entry));
    if (!el->fd_tab) grace_trap("oom", "failed to grow io_uring fd table");
    memset(el->fd_tab + el->fd_cap, 0, (size_t)(ncap - el->fd_cap) * sizeof(grace_uring_fd_entry));
    el->fd_cap = ncap;
}

static void grace_uring_push_rearm(GraceEventLoop *el, int fd) {
    if (el->rearm_len >= el->rearm_cap) {
        int ncap = el->rearm_cap ? el->rearm_cap * 2 : 128;
        el->rearm_fds = (int *)realloc(el->rearm_fds, (size_t)ncap * sizeof(int));
        if (!el->rearm_fds) grace_trap("oom", "failed to grow io_uring rearm queue");
        el->rearm_cap = ncap;
    }
    el->rearm_fds[el->rearm_len++] = fd;
}

static int grace_uring_flush_sq(GraceEventLoop *el) {
    if (el->sq_pending == 0) return 0;
    uint32_t to_sub = el->sq_pending;
    el->sq_pending = 0;
    long r = syscall(GRACE_NR_IO_URING_ENTER, el->ring_fd, to_sub, 0u, 0u, NULL, 0);
    return (r < 0) ? -1 : 0;
}

static grace_io_uring_sqe *grace_uring_get_sqe(GraceEventLoop *el) {
    uint32_t mask = *el->sq_mask;
    uint32_t head = __atomic_load_n(el->sq_head, __ATOMIC_ACQUIRE);
    uint32_t tail = *el->sq_tail;
    if (tail - head >= mask + 1) {
        if (grace_uring_flush_sq(el) < 0) return NULL;
        head = __atomic_load_n(el->sq_head, __ATOMIC_ACQUIRE);
        if (tail - head >= mask + 1) return NULL;
    }
    uint32_t idx = tail & mask;
    grace_io_uring_sqe *sqe = &el->sqes[idx];
    memset(sqe, 0, sizeof(*sqe));
    el->sq_array[idx] = idx;
    __atomic_store_n(el->sq_tail, tail + 1, __ATOMIC_RELEASE);
    el->sq_pending++;
    return sqe;
}

static void grace_uring_arm_fd(GraceEventLoop *el, int fd) {
    if (fd < 0 || fd >= el->fd_cap) return;
    grace_uring_fd_entry *e = &el->fd_tab[fd];
    if (!e->active || e->armed) return;
    grace_io_uring_sqe *sqe = grace_uring_get_sqe(el);
    if (!sqe) return;
    sqe->opcode = GRACE_IORING_OP_POLL_ADD;
    sqe->fd = fd;
    sqe->len = el->uring_multishot ? GRACE_IORING_POLL_ADD_MULTI : 0u;
    sqe->poll32_events = grace_uring_poll_mask((int)e->mask);
    sqe->user_data = grace_uring_make_ud(fd, e->gen);
    e->armed = 1;
}

static void grace_uring_arm_wake(GraceEventLoop *el) {
    if (el->wake_armed || el->wake_fd < 0) return;
    grace_io_uring_sqe *sqe = grace_uring_get_sqe(el);
    if (!sqe) return;
    sqe->opcode = GRACE_IORING_OP_POLL_ADD;
    sqe->fd = el->wake_fd;
    sqe->poll32_events = POLLIN;
    sqe->user_data = GRACE_URING_UD_WAKE;
    el->wake_armed = 1;
}

static int grace_uring_try_init_flags(GraceEventLoop *el, int defer_worker_enable) {
    grace_io_uring_params p;
    long fd = -1;
    uint8_t disabled = 0;
    if (defer_worker_enable) {
        memset(&p, 0, sizeof(p));
        p.flags = GRACE_IORING_SETUP_R_DISABLED | GRACE_IORING_SETUP_SINGLE_ISSUER | GRACE_IORING_SETUP_DEFER_TASKRUN;
        fd = syscall(GRACE_NR_IO_URING_SETUP, 1024u, &p);
        if (fd >= 0) disabled = 1;
    }
    if (fd < 0) {
        memset(&p, 0, sizeof(p));
        p.flags = GRACE_IORING_SETUP_COOP_TASKRUN;
        fd = syscall(GRACE_NR_IO_URING_SETUP, 1024u, &p);
    }
    if (fd < 0) {
        memset(&p, 0, sizeof(p));
        fd = syscall(GRACE_NR_IO_URING_SETUP, 1024u, &p);
        if (fd < 0) return -1;
    }

    size_t sring_sz = p.sq_off.array + p.sq_entries * sizeof(uint32_t);
    size_t cring_sz = p.cq_off.cqes + p.cq_entries * sizeof(grace_io_uring_cqe);
    void *sptr = mmap(NULL, sring_sz, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_POPULATE, (int)fd, GRACE_IORING_OFF_SQ_RING);
    if (sptr == MAP_FAILED) { close((int)fd); return -1; }
    void *cptr = mmap(NULL, cring_sz, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_POPULATE, (int)fd, GRACE_IORING_OFF_CQ_RING);
    if (cptr == MAP_FAILED) { munmap(sptr, sring_sz); close((int)fd); return -1; }
    size_t sqes_sz = p.sq_entries * sizeof(grace_io_uring_sqe);
    void *sqes = mmap(NULL, sqes_sz, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_POPULATE, (int)fd, GRACE_IORING_OFF_SQES);
    if (sqes == MAP_FAILED) { munmap(cptr, cring_sz); munmap(sptr, sring_sz); close((int)fd); return -1; }

    el->backend_kind = 1;
    el->ring_fd = (int)fd;
    el->sq_ring_ptr = sptr; el->sq_ring_sz = sring_sz;
    el->cq_ring_ptr = cptr; el->cq_ring_sz = cring_sz;
    el->sqes = (grace_io_uring_sqe *)sqes; el->sqes_sz = sqes_sz;

    uint8_t *sb = (uint8_t *)sptr;
    uint8_t *cb = (uint8_t *)cptr;
    el->sq_head  = (uint32_t *)(sb + p.sq_off.head);
    el->sq_tail  = (uint32_t *)(sb + p.sq_off.tail);
    el->sq_mask  = (uint32_t *)(sb + p.sq_off.ring_mask);
    el->sq_array = (uint32_t *)(sb + p.sq_off.array);
    el->cq_head  = (uint32_t *)(cb + p.cq_off.head);
    el->cq_tail  = (uint32_t *)(cb + p.cq_off.tail);
    el->cq_mask  = (uint32_t *)(cb + p.cq_off.ring_mask);
    el->cqes     = (grace_io_uring_cqe *)(cb + p.cq_off.cqes);
    el->uring_features = p.features;
    el->uring_multishot = (p.features & GRACE_IORING_FEAT_EXT_ARG) ? 1u : 0u;
    el->uring_disabled = disabled;

    el->wake_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    grace_uring_arm_wake(el);
    return 0;
}

static int grace_uring_try_init(GraceEventLoop *el) {
    return grace_uring_try_init_flags(el, 0);
}

static void grace_evloop_uring_enable(GraceEventLoop *el) {
    if (el && el->backend_kind == 1 && el->uring_disabled) {
        syscall(GRACE_NR_IO_URING_REGISTER, el->ring_fd, GRACE_IORING_REGISTER_ENABLE_RINGS, NULL, 0);
        el->uring_disabled = 0;
    }
}

static int grace_epoll_init(GraceEventLoop *el) {
    el->ep_fd = epoll_create1(EPOLL_CLOEXEC);
    if (el->ep_fd < 0) return -1;
    el->backend_kind = 2;
    el->ep_cap = 1024;
    el->ep_events = (struct epoll_event *)malloc((size_t)el->ep_cap * sizeof(struct epoll_event));
    if (!el->ep_events) grace_trap("oom", "failed to allocate epoll events");
    el->wake_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (el->wake_fd >= 0) {
        struct epoll_event ev;
        memset(&ev, 0, sizeof(ev));
        ev.events = EPOLLIN | EPOLLET;
        ev.data.u64 = 0xFFFFFFFFFFFFFFFFULL;
        epoll_ctl(el->ep_fd, EPOLL_CTL_ADD, el->wake_fd, &ev);
    }
    return 0;
}
#endif

GraceEventLoop *grace_evloop_with_backend(const char *backend) {
    grace_net_init();
    GraceEventLoop *el = (GraceEventLoop *)calloc(1, sizeof(GraceEventLoop));
    if (!el) grace_trap("oom", "failed to allocate EventLoop");
#if defined(__linux__)
    el->ring_fd = -1;
    el->ep_fd = -1;
    el->wake_fd = -1;
    int want_epoll = (backend && strcmp(backend, "epoll") == 0);
    if (!want_epoll && grace_uring_try_init(el) == 0) {
        return el;
    }
    if (grace_epoll_init(el) != 0) {
        free(el);
        grace_trap("net_error", "failed to create Linux epoll/io_uring EventLoop");
    }
    return el;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
    (void)backend;
    el->kq_fd = kqueue();
    if (el->kq_fd < 0) {
        free(el);
        grace_trap("net_error", "failed to create kqueue EventLoop");
    }
    el->backend_kind = 3;
    el->kq_cap = 1024;
    el->kq_events = (struct kevent *)malloc((size_t)el->kq_cap * sizeof(struct kevent));
    if (!el->kq_events) grace_trap("oom", "failed to allocate kqueue events");
    struct kevent kev;
    EV_SET(&kev, 1, EVFILT_USER, EV_ADD | EV_CLEAR, 0, 0, NULL);
    kevent(el->kq_fd, &kev, 1, NULL, 0, NULL);
    return el;
#elif defined(_WIN32)
    (void)backend;
    el->backend_kind = 4;
    el->wake_r = GRACE_INVALID_SOCK;
    el->wake_w = GRACE_INVALID_SOCK;
    /* Create loopback wakeup socket pair for cross-thread wake() */
    grace_sock_t lst = socket(AF_INET, SOCK_STREAM, 0);
    if (grace_sock_valid(lst)) {
        struct sockaddr_in a; memset(&a, 0, sizeof(a));
        a.sin_family = AF_INET; a.sin_addr.s_addr = htonl(INADDR_LOOPBACK); a.sin_port = 0;
        if (bind(lst, (struct sockaddr *)&a, sizeof(a)) == 0 && listen(lst, 1) == 0) {
            int alen = (int)sizeof(a);
            getsockname(lst, (struct sockaddr *)&a, &alen);
            el->wake_w = socket(AF_INET, SOCK_STREAM, 0);
            if (grace_sock_valid(el->wake_w) && connect(el->wake_w, (struct sockaddr *)&a, sizeof(a)) == 0) {
                el->wake_r = accept(lst, NULL, NULL);
                if (grace_sock_valid(el->wake_r)) {
                    grace_sock_set_nonblocking_raw(el->wake_r, 1);
                    grace_sock_set_nonblocking_raw(el->wake_w, 1);
                    grace_sock_set_nodelay_raw(el->wake_w, 1);
                }
            }
        }
        grace_sock_close(lst);
    }
    return el;
#endif
}

static GraceEventLoop *grace_evloop_new_worker(void) {
#if defined(__linux__)
    grace_net_init();
    GraceEventLoop *el = (GraceEventLoop *)calloc(1, sizeof(GraceEventLoop));
    if (!el) grace_trap("oom", "failed to allocate EventLoop");
    el->ring_fd = -1;
    el->ep_fd = -1;
    el->wake_fd = -1;
    if (grace_uring_try_init_flags(el, 1) == 0) return el;
    if (grace_epoll_init(el) != 0) {
        free(el);
        grace_trap("net_error", "failed to create Linux epoll/io_uring EventLoop");
    }
    return el;
#else
    return grace_evloop_with_backend("auto");
#endif
}

GraceEventLoop *grace_evloop_new(void) {
    return grace_evloop_with_backend("auto");
}

char *grace_evloop_backend(GraceEventLoop *el) {
    if (!el) return grace_str_dup("none");
    if (el->backend_kind == 1) return grace_str_dup("io_uring");
    if (el->backend_kind == 2) return grace_str_dup("epoll");
    if (el->backend_kind == 3) return grace_str_dup("kqueue");
    if (el->backend_kind == 4) return grace_str_dup("wsapoll");
    return grace_str_dup("unknown");
}

int64_t grace_evloop_add(GraceEventLoop *el, int64_t fd_i64, int64_t events, int64_t token) {
    if (!el) return 0;
#if defined(__linux__)
    int fd = (int)fd_i64;
    if (fd < 0) return 0;
    if (el->backend_kind == 1) {
        grace_uring_ensure_fd(el, fd);
        grace_uring_fd_entry *e = &el->fd_tab[fd];
        if (e->active && e->armed) {
            grace_io_uring_sqe *rm = grace_uring_get_sqe(el);
            if (rm) {
                rm->opcode = GRACE_IORING_OP_POLL_REMOVE;
                rm->addr = grace_uring_make_ud(fd, e->gen);
                rm->user_data = GRACE_URING_UD_REMOVE;
            }
        }
        e->token = token;
        e->mask = (uint8_t)events;
        e->gen++;
        e->active = 1;
        e->armed = 0;
        grace_uring_arm_fd(el, fd);
        return 1;
    }
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLRDHUP;
    if (events & GRACE_NET_READABLE) ev.events |= EPOLLIN;
    if (events & GRACE_NET_WRITABLE) ev.events |= EPOLLOUT;
    ev.data.u64 = (uint64_t)token;
    return epoll_ctl(el->ep_fd, EPOLL_CTL_ADD, fd, &ev) == 0 ? 1 : 0;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
    int fd = (int)fd_i64;
    struct kevent kev[2];
    int n = 0;
    if (events & GRACE_NET_READABLE) {
        EV_SET(&kev[n++], (uintptr_t)fd, EVFILT_READ, EV_ADD | EV_CLEAR, 0, 0, (void *)(intptr_t)token);
    }
    if (events & GRACE_NET_WRITABLE) {
        EV_SET(&kev[n++], (uintptr_t)fd, EVFILT_WRITE, EV_ADD | EV_CLEAR, 0, 0, (void *)(intptr_t)token);
    }
    if (n == 0) return 1;
    return kevent(el->kq_fd, kev, n, NULL, 0, NULL) >= 0 ? 1 : 0;
#elif defined(_WIN32)
    grace_sock_t fd = (grace_sock_t)(uintptr_t)fd_i64;
    for (int i = 0; i < el->len; i++) {
        if (el->entries[i].fd == fd) {
            el->entries[i].mask = (int)events;
            el->entries[i].token = token;
            return 1;
        }
    }
    if (el->len >= el->cap) {
        el->cap = el->cap ? el->cap * 2 : 64;
        el->entries = (grace_wsapoll_entry *)realloc(el->entries, (size_t)el->cap * sizeof(grace_wsapoll_entry));
    }
    el->entries[el->len].fd = fd;
    el->entries[el->len].token = token;
    el->entries[el->len].mask = (int)events;
    el->len++;
    return 1;
#endif
}

int64_t grace_evloop_mod(GraceEventLoop *el, int64_t fd_i64, int64_t events, int64_t token) {
    if (!el) return 0;
#if defined(__linux__)
    int fd = (int)fd_i64;
    if (fd < 0) return 0;
    if (el->backend_kind == 1) {
        return grace_evloop_add(el, fd_i64, events, token);
    }
    struct epoll_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.events = EPOLLRDHUP;
    if (events & GRACE_NET_READABLE) ev.events |= EPOLLIN;
    if (events & GRACE_NET_WRITABLE) ev.events |= EPOLLOUT;
    ev.data.u64 = (uint64_t)token;
    return epoll_ctl(el->ep_fd, EPOLL_CTL_MOD, fd, &ev) == 0 ? 1 : 0;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
    int fd = (int)fd_i64;
    struct kevent kev[2];
    EV_SET(&kev[0], (uintptr_t)fd, EVFILT_READ,
           (events & GRACE_NET_READABLE) ? (EV_ADD | EV_CLEAR) : EV_DELETE, 0, 0, (void *)(intptr_t)token);
    EV_SET(&kev[1], (uintptr_t)fd, EVFILT_WRITE,
           (events & GRACE_NET_WRITABLE) ? (EV_ADD | EV_CLEAR) : EV_DELETE, 0, 0, (void *)(intptr_t)token);
    kevent(el->kq_fd, &kev[0], 1, NULL, 0, NULL);
    kevent(el->kq_fd, &kev[1], 1, NULL, 0, NULL);
    return 1;
#elif defined(_WIN32)
    return grace_evloop_add(el, fd_i64, events, token);
#endif
}

int64_t grace_evloop_del(GraceEventLoop *el, int64_t fd_i64) {
    if (!el) return 0;
#if defined(__linux__)
    int fd = (int)fd_i64;
    if (fd < 0) return 0;
    if (el->backend_kind == 1) {
        if (fd < el->fd_cap && el->fd_tab[fd].active) {
            grace_uring_fd_entry *e = &el->fd_tab[fd];
            if (e->armed) {
                grace_io_uring_sqe *rm = grace_uring_get_sqe(el);
                if (rm) {
                    rm->opcode = GRACE_IORING_OP_POLL_REMOVE;
                    rm->addr = grace_uring_make_ud(fd, e->gen);
                    rm->user_data = GRACE_URING_UD_REMOVE;
                }
            }
            e->active = 0;
            e->armed = 0;
            e->gen++;
        }
        return 1;
    }
    return epoll_ctl(el->ep_fd, EPOLL_CTL_DEL, fd, NULL) == 0 ? 1 : 0;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
    int fd = (int)fd_i64;
    struct kevent kev[2];
    EV_SET(&kev[0], (uintptr_t)fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
    EV_SET(&kev[1], (uintptr_t)fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
    kevent(el->kq_fd, &kev[0], 1, NULL, 0, NULL);
    kevent(el->kq_fd, &kev[1], 1, NULL, 0, NULL);
    return 1;
#elif defined(_WIN32)
    grace_sock_t fd = (grace_sock_t)(uintptr_t)fd_i64;
    for (int i = 0; i < el->len; i++) {
        if (el->entries[i].fd == fd) {
            el->entries[i] = el->entries[--el->len];
            return 1;
        }
    }
    return 0;
#endif
}

void grace_evloop_wake(GraceEventLoop *el) {
    if (!el) return;
#if defined(__linux__)
    if (el->wake_fd >= 0) {
        uint64_t one = 1;
        ssize_t _r = write(el->wake_fd, &one, sizeof(one));
        (void)_r;
    }
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
    struct kevent kev;
    EV_SET(&kev, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
    kevent(el->kq_fd, &kev, 1, NULL, 0, NULL);
#elif defined(_WIN32)
    if (grace_sock_valid(el->wake_w)) {
        char b = 1;
        send(el->wake_w, &b, 1, 0);
    }
#endif
}

#if defined(__linux__)
static inline int grace_uring_submit_send(GraceEventLoop *el, int fd, const void *buf, uint32_t len, uint32_t slot_idx, int is_keepalive) {
    if (!el || el->backend_kind != 1) return 0;
    grace_io_uring_sqe *sqe = grace_uring_get_sqe(el);
    if (!sqe) return 0;
    sqe->opcode = GRACE_IORING_OP_SEND;
    sqe->fd = fd;
    sqe->addr = (uint64_t)(uintptr_t)buf;
    sqe->len = len;
    sqe->poll32_events = MSG_NOSIGNAL;
    sqe->user_data = GRACE_URING_UD_SEND_TAG | (uint64_t)slot_idx;
    if (is_keepalive) el->uring_ka_sends++;
    return 1;
}

static inline int grace_uring_submit_recv(GraceEventLoop *el, int fd, void *buf, uint32_t len, uint32_t slot_idx) {
    if (!el || el->backend_kind != 1) return 0;
    grace_io_uring_sqe *sqe = grace_uring_get_sqe(el);
    if (!sqe) return 0;
    sqe->opcode = GRACE_IORING_OP_RECV;
    sqe->fd = fd;
    sqe->addr = (uint64_t)(uintptr_t)buf;
    sqe->len = len;
    sqe->poll32_events = 0;
    sqe->user_data = GRACE_URING_UD_RECV_TAG | (uint64_t)slot_idx;
    return 1;
}

static inline void grace_uring_submit_cancel(GraceEventLoop *el, uint64_t target_ud) {
    if (!el || el->backend_kind != 1) return;
    grace_io_uring_sqe *sqe = grace_uring_get_sqe(el);
    if (!sqe) return;
    sqe->opcode = GRACE_IORING_OP_ASYNC_CANCEL;
    sqe->addr = target_ud;
    sqe->user_data = GRACE_URING_UD_CANCEL;
}
#endif

/* Raw C poll used by both `std.net.EventLoop.poll` and the async `HttpServer`!
 * If `out_res` is non-NULL on Linux `io_uring`, also dispatches batched SEND/RECV completions. */
static int64_t grace_evloop_poll_http(
    GraceEventLoop *el, int64_t *out_tokens, int64_t *out_events, int32_t *out_res, int64_t max_events, int64_t timeout_ms
) {
    if (!el || max_events <= 0) return 0;
#if defined(__linux__)
    if (el->backend_kind == 1) {
        /* Re-arm any fds that fired during the previous poll batch */
        for (int i = 0; i < el->rearm_len; i++) {
            grace_uring_arm_fd(el, el->rearm_fds[i]);
        }
        el->rearm_len = 0;
        grace_uring_arm_wake(el);

        uint32_t head = *el->cq_head;
        uint32_t tail = __atomic_load_n(el->cq_tail, __ATOMIC_ACQUIRE);
        int has_ready = (head != tail);

        uint32_t to_sub = el->sq_pending;
        el->sq_pending = 0;
        uint32_t ka_sends = el->uring_ka_sends;
        el->uring_ka_sends = 0;
        uint32_t min_complete = (!has_ready && timeout_ms != 0) ? 1u : 0u;
        uint32_t enter_flags = (min_complete > 0) ? GRACE_IORING_ENTER_GETEVENTS : 0u;

        if (!has_ready && timeout_ms > 0 && (el->uring_features & GRACE_IORING_FEAT_EXT_ARG)) {
            /* Zero-SQE kernel timeout via IORING_ENTER_EXT_ARG.
             * When keep-alive SENDs + RECVs are batched together, request `ka_sends + 1` CQEs
             * so the kernel delivers all synchronous SENDs AND waits for the next RECV(s) in ONE syscall! */
            uint32_t want = (ka_sends > 0) ? (ka_sends + 1u) : 1u;
            if (want > (uint32_t)max_events) want = (uint32_t)max_events;
            int64_t eff_ms = (ka_sends > 0 && timeout_ms > 5) ? 5 : timeout_ms;
            el->timeout_ts.tv_sec = eff_ms / 1000;
            el->timeout_ts.tv_nsec = (eff_ms % 1000) * 1000000LL;
            grace_io_uring_getevents_arg arg;
            arg.sigmask = 0;
            arg.sigmask_sz = 0;
            arg.pad = 0;
            arg.ts = (uint64_t)(uintptr_t)&el->timeout_ts;
            long r = syscall(GRACE_NR_IO_URING_ENTER, el->ring_fd, to_sub, want,
                             GRACE_IORING_ENTER_GETEVENTS | GRACE_IORING_ENTER_EXT_ARG,
                             &arg, sizeof(arg));
            if (r < 0 && errno != EINTR && errno != ETIME) {
                return 0;
            }
        } else {
            if (!has_ready && timeout_ms > 0) {
                grace_io_uring_sqe *tsqe = grace_uring_get_sqe(el);
                if (tsqe) {
                    el->timeout_ts.tv_sec = timeout_ms / 1000;
                    el->timeout_ts.tv_nsec = (timeout_ms % 1000) * 1000000LL;
                    tsqe->opcode = GRACE_IORING_OP_TIMEOUT;
                    tsqe->fd = -1;
                    tsqe->addr = (uint64_t)(uintptr_t)&el->timeout_ts;
                    tsqe->len = 1;
                    tsqe->off = 1;
                    tsqe->user_data = GRACE_URING_UD_TIMEOUT;
                    to_sub += el->sq_pending;
                    el->sq_pending = 0;
                }
            }
            if (to_sub > 0 || min_complete > 0) {
                long r = syscall(GRACE_NR_IO_URING_ENTER, el->ring_fd, to_sub, min_complete, enter_flags, NULL, 0);
                if (r < 0 && errno != EINTR && errno != ETIME) {
                    return 0;
                }
            }
        }

        /* Drain CQEs lock-free from user-space shared memory ring */
        head = *el->cq_head;
        tail = __atomic_load_n(el->cq_tail, __ATOMIC_ACQUIRE);
        uint32_t mask = *el->cq_mask;
        int64_t count = 0;
        while (head != tail && count < max_events) {
            grace_io_uring_cqe *cqe = &el->cqes[head & mask];
            uint64_t ud = cqe->user_data;
            int32_t res = cqe->res;
            uint32_t cflags = cqe->flags;
            head++;
            if (ud & 0x8000000000000000ULL) {
                uint64_t tag = ud & GRACE_URING_UD_TAG_MASK;
                if (tag == GRACE_URING_UD_SEND_TAG) {
                    if (out_res) {
                        out_tokens[count] = (int64_t)((uint32_t)ud) + 1;
                        out_events[count] = GRACE_NET_URING_SEND;
                        out_res[count] = res;
                        count++;
                    }
                    continue;
                }
                if (tag == GRACE_URING_UD_RECV_TAG) {
                    if (out_res) {
                        out_tokens[count] = (int64_t)((uint32_t)ud) + 1;
                        out_events[count] = GRACE_NET_URING_RECV;
                        out_res[count] = res;
                        count++;
                    }
                    continue;
                }
                if (ud == GRACE_URING_UD_WAKE) {
                    el->wake_armed = 0;
                    if (el->wake_fd >= 0) {
                        uint64_t v = 0;
                        ssize_t _r = read(el->wake_fd, &v, sizeof(v));
                        (void)_r;
                    }
                }
                continue;
            }
            int fd = (int)(ud & 0xFFFFFFFFu);
            uint32_t gen = (uint32_t)((ud >> 32) & 0x7FFFFFFFu);
            if (fd < 0 || fd >= el->fd_cap) continue;
            grace_uring_fd_entry *e = &el->fd_tab[fd];
            if (!e->active || e->gen != gen) continue;
            if (res == -EINVAL && el->uring_multishot) {
                el->uring_multishot = 0;
                e->armed = 0;
                grace_uring_push_rearm(el, fd);
                continue;
            }
            if (!(cflags & GRACE_IORING_CQE_F_MORE)) {
                e->armed = 0;
                grace_uring_push_rearm(el, fd);
            }
            if (res < 0) continue;
            int64_t ev = 0;
            if (res & POLLIN) ev |= GRACE_NET_READABLE;
            if (res & POLLOUT) ev |= GRACE_NET_WRITABLE;
            if (res & (POLLHUP | POLLRDHUP)) ev |= GRACE_NET_HUP;
            if (res & POLLERR) ev |= GRACE_NET_ERROR;
            if (ev != 0) {
                out_tokens[count] = e->token;
                out_events[count] = ev;
                if (out_res) out_res[count] = 0;
                count++;
            }
        }
        __atomic_store_n(el->cq_head, head, __ATOMIC_RELEASE);
        return count;
    }

    /* Linux epoll backend */
    if (max_events > el->ep_cap) {
        el->ep_cap = (int)max_events;
        el->ep_events = (struct epoll_event *)realloc(el->ep_events, (size_t)el->ep_cap * sizeof(struct epoll_event));
    }
    int n = epoll_wait(el->ep_fd, el->ep_events, (int)max_events, (int)timeout_ms);
    if (n <= 0) return 0;
    int64_t count = 0;
    for (int i = 0; i < n; i++) {
        if (el->ep_events[i].data.u64 == 0xFFFFFFFFFFFFFFFFULL) {
            uint64_t v = 0;
            ssize_t _r = read(el->wake_fd, &v, sizeof(v));
            (void)_r;
            continue;
        }
        uint32_t e = el->ep_events[i].events;
        int64_t ev = 0;
        if (e & EPOLLIN) ev |= GRACE_NET_READABLE;
        if (e & EPOLLOUT) ev |= GRACE_NET_WRITABLE;
        if (e & (EPOLLHUP | EPOLLRDHUP)) ev |= GRACE_NET_HUP;
        if (e & EPOLLERR) ev |= GRACE_NET_ERROR;
        out_tokens[count] = (int64_t)el->ep_events[i].data.u64;
        out_events[count] = ev;
        if (out_res) out_res[count] = 0;
        count++;
    }
    return count;
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
    (void)out_res;
    if (max_events > el->kq_cap) {
        el->kq_cap = (int)max_events;
        el->kq_events = (struct kevent *)realloc(el->kq_events, (size_t)el->kq_cap * sizeof(struct kevent));
    }
    struct timespec ts, *tsp = NULL;
    if (timeout_ms >= 0) {
        ts.tv_sec = timeout_ms / 1000;
        ts.tv_nsec = (timeout_ms % 1000) * 1000000L;
        tsp = &ts;
    }
    int n = kevent(el->kq_fd, NULL, 0, el->kq_events, (int)max_events, tsp);
    if (n <= 0) return 0;
    int64_t count = 0;
    for (int i = 0; i < n; i++) {
        if (el->kq_events[i].filter == EVFILT_USER) continue;
        int64_t ev = 0;
        if (el->kq_events[i].filter == EVFILT_READ) ev |= GRACE_NET_READABLE;
        if (el->kq_events[i].filter == EVFILT_WRITE) ev |= GRACE_NET_WRITABLE;
        if (el->kq_events[i].flags & EV_EOF) ev |= GRACE_NET_HUP;
        if (el->kq_events[i].flags & EV_ERROR) ev |= GRACE_NET_ERROR;
        out_tokens[count] = (int64_t)(intptr_t)el->kq_events[i].udata;
        out_events[count] = ev;
        count++;
    }
    return count;
#elif defined(_WIN32)
    (void)out_res;
    int total = el->len + (grace_sock_valid(el->wake_r) ? 1 : 0);
    if (total == 0) {
        if (timeout_ms > 0) Sleep((DWORD)timeout_ms);
        return 0;
    }
    if (total > el->pfds_cap) {
        el->pfds_cap = total + 16;
        el->pfds = (struct pollfd *)realloc(el->pfds, (size_t)el->pfds_cap * sizeof(struct pollfd));
    }
    int idx = 0;
    if (grace_sock_valid(el->wake_r)) {
        el->pfds[idx].fd = el->wake_r;
        el->pfds[idx].events = POLLRDNORM;
        el->pfds[idx].revents = 0;
        idx++;
    }
    int base = idx;
    for (int i = 0; i < el->len; i++) {
        el->pfds[idx].fd = el->entries[i].fd;
        short ev = 0;
        if (el->entries[i].mask & GRACE_NET_READABLE) ev |= POLLRDNORM;
        if (el->entries[i].mask & GRACE_NET_WRITABLE) ev |= POLLWRNORM;
        el->pfds[idx].events = ev;
        el->pfds[idx].revents = 0;
        idx++;
    }
    int r = WSAPoll(el->pfds, (ULONG)total, (INT)timeout_ms);
    if (r <= 0) return 0;
    if (base == 1 && (el->pfds[0].revents & POLLRDNORM)) {
        char drain[64];
        while (recv(el->wake_r, drain, sizeof(drain), 0) > 0) {}
    }
    int64_t count = 0;
    for (int i = 0; i < el->len && count < max_events; i++) {
        short re = el->pfds[base + i].revents;
        if (re == 0) continue;
        int64_t ev = 0;
        if (re & POLLRDNORM) ev |= GRACE_NET_READABLE;
        if (re & POLLWRNORM) ev |= GRACE_NET_WRITABLE;
        if (re & POLLHUP) ev |= GRACE_NET_HUP;
        if (re & (POLLERR | POLLNVAL)) ev |= GRACE_NET_ERROR;
        out_tokens[count] = el->entries[i].token;
        out_events[count] = ev;
        count++;
    }
    return count;
#endif
}

static int64_t grace_evloop_poll_raw(
    GraceEventLoop *el, int64_t *out_tokens, int64_t *out_events, int64_t max_events, int64_t timeout_ms
) {
    return grace_evloop_poll_http(el, out_tokens, out_events, NULL, max_events, timeout_ms);
}

int64_t grace_evloop_poll(GraceEventLoop *el, GraceVec *tokens, GraceVec *events, int64_t max_events, int64_t timeout_ms) {
    if (!el || !tokens || !events || max_events <= 0) return 0;
    tokens->len = 0;
    events->len = 0;
    grace_buf_reserve(tokens, max_events, 8);
    grace_buf_reserve(events, max_events, 8);
    int64_t n = grace_evloop_poll_raw(el, tokens->data, events->data, max_events, timeout_ms);
    tokens->len = n;
    events->len = n;
    return n;
}

void grace_evloop_free(GraceEventLoop *el) {
    if (!el) return;
#if defined(__linux__)
    if (el->wake_fd >= 0) close(el->wake_fd);
    if (el->backend_kind == 1) {
        if (el->sqes) munmap(el->sqes, el->sqes_sz);
        if (el->cq_ring_ptr) munmap(el->cq_ring_ptr, el->cq_ring_sz);
        if (el->sq_ring_ptr) munmap(el->sq_ring_ptr, el->sq_ring_sz);
        if (el->ring_fd >= 0) close(el->ring_fd);
        free(el->fd_tab);
        free(el->rearm_fds);
    } else if (el->backend_kind == 2) {
        if (el->ep_fd >= 0) close(el->ep_fd);
        free(el->ep_events);
    }
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
    if (el->kq_fd >= 0) close(el->kq_fd);
    free(el->kq_events);
#elif defined(_WIN32)
    grace_sock_close(el->wake_r);
    grace_sock_close(el->wake_w);
    free(el->entries);
    free(el->pfds);
#endif
    free(el);
}

/* ============================================================================
 * Raw Non-Blocking / Blocking TCP Socket Primitives (`TcpStream`, `TcpListener`)
 * ============================================================================ */

int64_t grace_net_tcp_connect_raw(const char *host, int64_t port, int64_t timeout_ms) {
    if (!host || !host[0] || port <= 0 || port > 65535) return -1;
    grace_net_init();
    char port_str[16];
    snprintf(port_str, sizeof(port_str), "%lld", (long long)port);
    struct addrinfo hints, *ai = NULL;
    memset(&hints, 0, sizeof(hints));
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, port_str, &hints, &ai) != 0 || !ai) return -1;

    grace_sock_t fd = GRACE_INVALID_SOCK;
    for (struct addrinfo *cur = ai; cur; cur = cur->ai_next) {
        fd = socket(cur->ai_family, cur->ai_socktype, cur->ai_protocol);
        if (!grace_sock_valid(fd)) continue;
        grace_sock_set_nodelay_raw(fd, 1);
        if (timeout_ms > 0) {
            grace_sock_set_nonblocking_raw(fd, 1);
            int rc = connect(fd, cur->ai_addr, (int)cur->ai_addrlen);
            if (rc == 0) {
                grace_sock_set_nonblocking_raw(fd, 0);
                grace_sock_set_timeout_ms(fd, (int)timeout_ms);
                break;
            }
#ifdef _WIN32
            int inprog = (WSAGetLastError() == WSAEWOULDBLOCK || WSAGetLastError() == WSAEINPROGRESS);
#else
            int inprog = (errno == EINPROGRESS);
#endif
            if (inprog) {
#ifdef _WIN32
                struct pollfd pfd; pfd.fd = fd; pfd.events = POLLWRNORM; pfd.revents = 0;
                int pr = WSAPoll(&pfd, 1, (INT)timeout_ms);
#else
                struct pollfd pfd; pfd.fd = fd; pfd.events = POLLOUT; pfd.revents = 0;
                int pr = poll(&pfd, 1, (int)timeout_ms);
#endif
                if (pr > 0) {
                    int so_err = 0;
                    socklen_t slen = (socklen_t)sizeof(so_err);
                    if (getsockopt(fd, SOL_SOCKET, SO_ERROR, (char *)&so_err, &slen) == 0 && so_err == 0) {
                        grace_sock_set_nonblocking_raw(fd, 0);
                        grace_sock_set_timeout_ms(fd, (int)timeout_ms);
                        break;
                    }
                }
            }
            grace_sock_close(fd);
            fd = GRACE_INVALID_SOCK;
        } else {
            if (connect(fd, cur->ai_addr, (int)cur->ai_addrlen) == 0) break;
            grace_sock_close(fd);
            fd = GRACE_INVALID_SOCK;
        }
    }
    freeaddrinfo(ai);
    if (!grace_sock_valid(fd)) return -1;
    return (int64_t)(intptr_t)fd;
}

static grace_sock_t grace_net_listen_sock_raw(const char *host, int64_t port, int reuseport, int nonblocking, int64_t *bound_port_out) {
    grace_net_init();
    grace_sock_t srv = socket(AF_INET, SOCK_STREAM, 0);
    if (!grace_sock_valid(srv)) return GRACE_INVALID_SOCK;
    int yes = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, (int)sizeof(yes));
#if defined(SO_REUSEPORT) && !defined(_WIN32)
    if (reuseport) {
        setsockopt(srv, SOL_SOCKET, SO_REUSEPORT, (const char *)&yes, (int)sizeof(yes));
    }
#else
    (void)reuseport;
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
    if (bind(srv, (struct sockaddr *)&addr, (int)sizeof(addr)) != 0) {
        grace_sock_close(srv);
        return GRACE_INVALID_SOCK;
    }
    if (listen(srv, 4096) != 0) {
        grace_sock_close(srv);
        return GRACE_INVALID_SOCK;
    }
    if (nonblocking) grace_sock_set_nonblocking_raw(srv, 1);
    if (bound_port_out) {
        struct sockaddr_in bound;
        socklen_t blen = (socklen_t)sizeof(bound);
        if (getsockname(srv, (struct sockaddr *)&bound, &blen) == 0) {
            *bound_port_out = (int64_t)ntohs(bound.sin_port);
        } else {
            *bound_port_out = port;
        }
    }
    return srv;
}

int64_t grace_net_tcp_listen_raw(const char *host, int64_t port, int64_t reuseport) {
    grace_sock_t s = grace_net_listen_sock_raw(host, port, (int)reuseport, 0, NULL);
    return grace_sock_valid(s) ? (int64_t)(intptr_t)s : -1;
}

int64_t grace_net_sock_bound_port(int64_t fd_i64) {
    grace_sock_t s = (grace_sock_t)(intptr_t)fd_i64;
    if (!grace_sock_valid(s)) return 0;
    struct sockaddr_in bound;
    socklen_t blen = (socklen_t)sizeof(bound);
    if (getsockname(s, (struct sockaddr *)&bound, &blen) == 0) {
        return (int64_t)ntohs(bound.sin_port);
    }
    return 0;
}

int64_t grace_net_tcp_accept_raw(int64_t listen_fd_i64, int64_t nonblocking) {
    grace_sock_t lfd = (grace_sock_t)(intptr_t)listen_fd_i64;
    if (!grace_sock_valid(lfd)) return -1;
    struct sockaddr_in caddr;
    socklen_t clen = (socklen_t)sizeof(caddr);
#if defined(__linux__) && defined(SOCK_NONBLOCK)
    int flags = SOCK_CLOEXEC | (nonblocking ? SOCK_NONBLOCK : 0);
    grace_sock_t cfd = accept4(lfd, (struct sockaddr *)&caddr, &clen, flags);
#else
    grace_sock_t cfd = accept(lfd, (struct sockaddr *)&caddr, &clen);
    if (grace_sock_valid(cfd) && nonblocking) grace_sock_set_nonblocking_raw(cfd, 1);
#endif
    if (!grace_sock_valid(cfd)) {
        if (grace_sock_would_block()) return -2;
        return -1;
    }
    grace_sock_set_nodelay_raw(cfd, 1);
    return (int64_t)(intptr_t)cfd;
}

int64_t grace_net_fd_set_nonblocking(int64_t fd_i64, int64_t nb) {
    grace_sock_t s = (grace_sock_t)(intptr_t)fd_i64;
    if (!grace_sock_valid(s)) return 0;
    return grace_sock_set_nonblocking_raw(s, (int)nb) == 0 ? 1 : 0;
}

void grace_net_fd_set_nodelay(int64_t fd_i64, int64_t on) {
    grace_sock_t s = (grace_sock_t)(intptr_t)fd_i64;
    if (grace_sock_valid(s)) grace_sock_set_nodelay_raw(s, (int)on);
}

void grace_net_fd_set_timeout_ms(int64_t fd_i64, int64_t ms) {
    grace_sock_t s = (grace_sock_t)(intptr_t)fd_i64;
    if (grace_sock_valid(s)) grace_sock_set_timeout_ms(s, (int)ms);
}

void grace_net_fd_close(int64_t fd_i64) {
    grace_sock_t s = (grace_sock_t)(intptr_t)fd_i64;
    if (grace_sock_valid(s)) grace_sock_close(s);
}

/* Zero-copy read directly into `buf->data + buf->len`.
 * Returns: >0 bytes read, 0 on EOF, -2 on EAGAIN/EWOULDBLOCK, -1 on error. */
int64_t grace_net_fd_read_into(int64_t fd_i64, GraceBytes *buf, int64_t max_bytes) {
    grace_sock_t s = (grace_sock_t)(intptr_t)fd_i64;
    if (!grace_sock_valid(s) || !buf || max_bytes <= 0) return -1;
    grace_bytes_reserve(buf, max_bytes);
    for (;;) {
#ifdef _WIN32
        int n = recv(s, (char *)(buf->data + buf->len), (int)max_bytes, 0);
        if (n > 0) { buf->len += (int64_t)n; return (int64_t)n; }
        if (n == 0) return 0;
        if (grace_sock_would_block()) return -2;
        return -1;
#else
        ssize_t n = recv(s, buf->data + buf->len, (size_t)max_bytes, 0);
        if (n > 0) { buf->len += (int64_t)n; return (int64_t)n; }
        if (n == 0) return 0;
        if (errno == EINTR) continue;
        if (grace_sock_would_block()) return -2;
        return -1;
#endif
    }
}

/* Zero-copy write from `buf->data + off` of `len` bytes.
 * Returns: >0 bytes written, -2 on EAGAIN/EWOULDBLOCK, -1 on error. */
int64_t grace_net_fd_write_slice(int64_t fd_i64, GraceBytes *buf, int64_t off, int64_t len) {
    grace_sock_t s = (grace_sock_t)(intptr_t)fd_i64;
    if (!grace_sock_valid(s) || !buf || off < 0 || len < 0 || off + len > buf->len) return -1;
    if (len == 0) return 0;
    for (;;) {
#ifdef _WIN32
        int n = send(s, (const char *)(buf->data + off), (int)len, 0);
        if (n > 0) return (int64_t)n;
        if (n == 0) return 0;
        if (grace_sock_would_block()) return -2;
        return -1;
#else
        ssize_t n = send(s, buf->data + off, (size_t)len, MSG_NOSIGNAL);
        if (n > 0) return (int64_t)n;
        if (n == 0) return 0;
        if (errno == EINTR) continue;
        if (grace_sock_would_block()) return -2;
        return -1;
#endif
    }
}

int64_t grace_net_fd_write_all(int64_t fd_i64, GraceBytes *buf, int64_t off, int64_t len) {
    int64_t sent = 0;
    while (sent < len) {
        int64_t n = grace_net_fd_write_slice(fd_i64, buf, off + sent, len - sent);
        if (n > 0) { sent += n; continue; }
        if (n == -2) {
            /* Brief poll wait for socket writability if non-blocking */
#ifdef _WIN32
            struct pollfd pfd; pfd.fd = (grace_sock_t)(intptr_t)fd_i64; pfd.events = POLLWRNORM; pfd.revents = 0;
            if (WSAPoll(&pfd, 1, 5000) <= 0) return -1;
#else
            struct pollfd pfd; pfd.fd = (int)fd_i64; pfd.events = POLLOUT; pfd.revents = 0;
            if (poll(&pfd, 1, 5000) <= 0) return -1;
#endif
            continue;
        }
        return -1;
    }
    return sent;
}

/* ============================================================================
 * Cross-Platform OS System Root CA Store Loader (Linux / macOS / BSD / Windows)
 * ============================================================================ */

char *grace_net_system_ca_pem(void) {
    /* 1. Explicit env override (`GRACE_CA_FILE` or `SSL_CERT_FILE`) */
    const char *env_p = getenv("GRACE_CA_FILE");
    if (!env_p || !env_p[0]) env_p = getenv("SSL_CERT_FILE");
    if (env_p && env_p[0]) {
        FILE *f = fopen(env_p, "rb");
        if (f) {
            fseek(f, 0, SEEK_END);
            long sz = ftell(f);
            fseek(f, 0, SEEK_SET);
            if (sz > 0) {
                char *buf = (char *)malloc((size_t)sz + 1);
                if (buf) {
                    size_t nr = fread(buf, 1, (size_t)sz, f);
                    buf[nr] = '\0';
                    fclose(f);
                    return buf;
                }
            }
            fclose(f);
        }
    }

#if defined(_WIN32)
    /* Dynamically load Windows ROOT certificate store via crypt32.dll (zero extra link flags!) */
    typedef void *HCERTSTORE_T;
    typedef struct {
        unsigned long dwCertEncodingType;
        uint8_t *pbCertEncoded;
        unsigned long cbCertEncoded;
        void *pCertInfo;
        HCERTSTORE_T hCertStore;
    } GRACE_CERT_CONTEXT;
    typedef HCERTSTORE_T (WINAPI *CertOpenSystemStoreAFn)(uintptr_t, const char *);
    typedef const GRACE_CERT_CONTEXT *(WINAPI *CertEnumFn)(HCERTSTORE_T, const GRACE_CERT_CONTEXT *);
    typedef int (WINAPI *CertCloseFn)(HCERTSTORE_T, unsigned long);

    HMODULE c32 = LoadLibraryA("crypt32.dll");
    if (c32) {
        CertOpenSystemStoreAFn pOpen = (CertOpenSystemStoreAFn)(void *)GetProcAddress(c32, "CertOpenSystemStoreA");
        CertEnumFn pEnum = (CertEnumFn)(void *)GetProcAddress(c32, "CertEnumCertificatesInStore");
        CertCloseFn pClose = (CertCloseFn)(void *)GetProcAddress(c32, "CertCloseStore");
        if (pOpen && pEnum && pClose) {
            HCERTSTORE_T st = pOpen(0, "ROOT");
            if (st) {
                GraceStrBuilder *sb = grace_sb_with_capacity(65536);
                const GRACE_CERT_CONTEXT *ctx = NULL;
                while ((ctx = pEnum(st, ctx)) != NULL) {
                    if (ctx->pbCertEncoded && ctx->cbCertEncoded > 0) {
                        char *b64 = grace_b64_encode_raw(ctx->pbCertEncoded, (size_t)ctx->cbCertEncoded, B64_STD, 1);
                        grace_sb_push_str(sb, "-----BEGIN CERTIFICATE-----\n");
                        grace_sb_push_str(sb, b64);
                        grace_sb_push_str(sb, "\n-----END CERTIFICATE-----\n");
                        free(b64);
                    }
                }
                pClose(st, 0);
                char *out = grace_sb_finish(sb);
                grace_sb_free(sb);
                return out;
            }
        }
    }
    return grace_str_dup("");
#else
    static const char *PATHS[] = {
        "/etc/ssl/certs/ca-certificates.crt",
        "/etc/pki/tls/certs/ca-bundle.crt",
        "/etc/ssl/ca-bundle.pem",
        "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem",
        "/etc/ssl/cert.pem",
        "/usr/local/share/certs/ca-root-nss.crt",
        "/etc/certs/ca-certificates.crt",
        NULL
    };
    for (int i = 0; PATHS[i]; i++) {
        FILE *f = fopen(PATHS[i], "rb");
        if (!f) continue;
        fseek(f, 0, SEEK_END);
        long sz = ftell(f);
        fseek(f, 0, SEEK_SET);
        if (sz > 0) {
            char *buf = (char *)malloc((size_t)sz + 1);
            if (buf) {
                size_t nr = fread(buf, 1, (size_t)sz, f);
                buf[nr] = '\0';
                fclose(f);
                return buf;
            }
        }
        fclose(f);
    }
    return grace_str_dup("");
#endif
}
#endif /* !__wasm__ */
