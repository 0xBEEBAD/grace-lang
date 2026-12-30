// compiler/par.grace — Persistent Compiler Worker Pool.
//
// Lazily initializes a single process-wide `ThreadPool` once per compiler
// invocation and reuses its worker threads across all compiler phases
// (`parse`, `check`, `lower`, `own`, `verify`, `opt`, `codegen`).
//
// Main thread participates as worker `0`, eliminating thread spawn/join
// overhead between phases and keeping nested calls deadlock-free.

use std.sys
use std.str
use std.sync.{AtomicI64}
use std.thread.{ThreadPool}

static mut g_par_inited: i64 = 0
static mut g_par_n_bg1:  i64 = 0
static mut g_par_n_bg2:  i64 = 0
static mut g_par_max_w:  i64 = 0
static mut g_par_pool1:  ThreadPool = 0
static mut g_par_pool2:  ThreadPool = 0
static mut g_par_busy:   AtomicI64 = 0

fn par_detect_max_workers() -> i64 {
    if g_par_max_w > 0 { return g_par_max_w }
    var w: i64 = 0
    if sys.has_env("GRACE_THREADS") {
        w = str.parse_i64_or(sys.env("GRACE_THREADS"), 0)
    }
    if w <= 0 {
        w = sys.cpu_count()
    }
    if w < 1 { w = 1 }
    if w > 16 { w = 16 }
    g_par_max_w = w
    w
}

fn par_ensure_capacity(req_workers: i64) -> i64 {
    let max_w = par_detect_max_workers()
    var want = if req_workers > 0 && req_workers < max_w { req_workers } else { max_w }
    if want <= 1 { return 0 }
    if g_par_inited == 0 {
        g_par_inited = 1
        g_par_busy = AtomicI64.new(0)
        g_par_pool1 = ThreadPool.with_capacity(want - 1, 64)
        g_par_n_bg1 = g_par_pool1.size()
        g_par_n_bg2 = 0
        return g_par_n_bg1
    }
    let need_bg = want - 1
    if need_bg > g_par_n_bg1 + g_par_n_bg2 && g_par_n_bg2 == 0 {
        let extra = (max_w - 1) - g_par_n_bg1
        if extra > 0 {
            g_par_pool2 = ThreadPool.with_capacity(extra, 64)
            g_par_n_bg2 = g_par_pool2.size()
        }
    }
    g_par_n_bg1 + g_par_n_bg2
}

/// Returns the maximum parallel worker count available in this process (`1..16`).
pub fn par_max_workers() -> i64 {
    par_detect_max_workers()
}

/// Chooses an appropriate worker count for `total_units` of work, ensuring each
/// active worker gets at least `min_per_worker` units.
pub fn par_worker_count(total_units: i64, min_per_worker: i64) -> i64 {
    if total_units <= min_per_worker { return 1 }
    let max_w = par_detect_max_workers()
    if max_w <= 1 { return 1 }
    var w = total_units / min_per_worker
    if w > max_w { w = max_w }
    if w < 1 { w = 1 }
    w
}

/// Executes `job(wid)` for every `wid` in `0..n_workers-1` concurrently using the
/// persistent compiler worker pool (with the calling thread acting as worker `0`).
/// Safe against nested calls (falls back to sequential execution if pool is busy).
pub fn par_run(n_workers: i64, job: fn(i64)) {
    if n_workers <= 0 { return }
    if n_workers == 1 {
        job(0)
        return
    }
    if g_par_inited != 0 {
        if g_par_n_bg1 + g_par_n_bg2 <= 0 || !g_par_busy.cas(0, 1) {
            var w: i64 = 0
            while w < n_workers {
                job(w)
                w += 1
            }
            return
        }
        let _ = par_ensure_capacity(n_workers)
    } else {
        let n_bg = par_ensure_capacity(n_workers)
        if n_bg <= 0 || !g_par_busy.cas(0, 1) {
            var w: i64 = 0
            while w < n_workers {
                job(w)
                w += 1
            }
            return
        }
    }
    let n1 = g_par_n_bg1
    let n2 = g_par_n_bg2
    var used1 = false
    var used2 = false
    var w: i64 = 1
    while w < n_workers {
        let wid = w
        if w <= n1 || n2 <= 0 {
            if g_par_pool1.submit(|| { job(wid) }) {
                used1 = true
            } else {
                job(wid)
            }
        } else {
            if g_par_pool2.submit(|| { job(wid) }) {
                used2 = true
            } else {
                job(wid)
            }
        }
        w += 1
    }
    job(0)
    if used1 { g_par_pool1.wait() }
    if used2 { g_par_pool2.wait() }
    g_par_busy.store(0)
}

/// Executes `job(wid, task_id)` for every `task_id` in `0..n_tasks-1` across up to
/// `par_max_workers()` persistent threads using lock-free dynamic work-stealing.
/// Each thread receives a unique worker ID `wid` in `0..nw-1` to reuse per-worker scratch.
pub fn par_for(n_tasks: i64, job: fn(i64, i64)) {
    if n_tasks <= 0 { return }
    let max_w = par_detect_max_workers()
    let nw = if n_tasks < max_w { n_tasks } else { max_w }
    if nw <= 1 {
        var ti: i64 = 0
        while ti < n_tasks {
            job(0, ti)
            ti += 1
        }
        return
    }
    let cur = AtomicI64.new(0)
    par_run(nw, |wid: i64| {
        while true {
            let ti = cur.fetch_add(1)
            if ti >= n_tasks { break }
            job(wid, ti)
        }
    })
    cur.free()
}

/// Like `par_for`, but dispatches task IDs in the explicit priority sequence
/// `order[0..order.len()-1]` (e.g., LPT descending shard size) so the heaviest
/// shards always start at `t = 0`.
pub fn par_for_order(order: Vec[i64], job: fn(i64, i64)) {
    let n_tasks = order.len()
    if n_tasks <= 0 { return }
    let max_w = par_detect_max_workers()
    let nw = if n_tasks < max_w { n_tasks } else { max_w }
    if nw <= 1 {
        var ti: i64 = 0
        while ti < n_tasks {
            job(0, order[ti])
            ti += 1
        }
        return
    }
    let cur = AtomicI64.new(0)
    par_run(nw, |wid: i64| {
        while true {
            let ti = cur.fetch_add(1)
            if ti >= n_tasks { break }
            job(wid, order[ti])
        }
    })
    cur.free()
}
