//! Grace Library-Level Structured Concurrency (`std.task`).
//!
//! Provides structured task scopes (`task.scope`), linear `must struct Task[T]`
//! handles (requiring `.join()` or `.cancel()`), `task.race_ok`, and executor
//! inspection (`is_deterministic`, `is_multi_thread`) unifying deterministic
//! simulation (`with task.deterministic(seed)`) and multi-threaded execution
//! (`with task.multi_thread()`).

use __mem
use __atomic
use std.prelude.{Option, Result}
use std.rt_alloc
use std.rt_core

fn task_snapshot_cb(ptr: i64) -> i64 {
    if ptr == 0 || __mem.load_i64(ptr, 8) == 0 { return ptr }
    let n = __mem.closure_size(ptr)
    let dst = rt_alloc.grace_alloc(rt_alloc.rt_size_add(n, 24))
    __mem.store_i64(dst, 0, __mem.load_i64(ptr, 0))
    __mem.store_i64(dst, 8, dst + 24)
    __mem.store_i64(dst, 16, n)
    __mem.memcpy(dst + 24, __mem.load_i64(ptr, 8), n)
    dst
}

fn task_release_cb(ptr: i64) {
    if ptr != 0 && __mem.load_i64(ptr, 8) != 0 { rt_alloc.grace_free(ptr) }
}

struct TaskValBox[T] {
    val: T,
}

/// Shared control block for a spawned task (48 bytes):
///   [0]  thread_handle (0 if run inline / already joined)
///   [8]  callback_ptr  (heap snapshot to free after join)
///   [16] result_raw    (i64 bit pattern of T)
///   [24] state         (0=running, 1=done, 2=cancelled, 3=joined)
///   [32] refcount      (2 = Task handle + TaskScope; freed when reaches 0)
fn task_ctrl_new() -> i64 {
    let c = rt_alloc.grace_calloc(1, 48)
    __mem.store_i64(c, 32, 2)
    c
}

fn task_ctrl_release(c: i64) {
    if c == 0 { return }
    let prev = __atomic.fetch_add(c + 32, -1)
    if prev <= 1 {
        rt_alloc.grace_free(c)
    }
}

fn task_ctrl_finish(c: i64) -> i64 {
    if c == 0 { return 0 }
    let th = __mem.load_i64(c, 0)
    if th != 0 {
        let r = rt_core.grace_thread_join(th)
        __mem.store_i64(c, 16, r)
        __mem.store_i64(c, 0, 0)
        let cb = __mem.load_i64(c, 8)
        if cb != 0 {
            task_release_cb(cb)
            __mem.store_i64(c, 8, 0)
        }
        __mem.store_i64(c, 24, 3)
    }
    __mem.load_i64(c, 16)
}

/// Linear handle to a spawned structured task. Must be explicitly consumed via
/// `.join()` or `.cancel()` (unconsumed `Task[T]` is a compile-time error).
pub must struct Task[T] {
    ctrl: i64,
}

impl[T] Task[T] {
    /// Returns `true` if the task has already finished or been cancelled.
    pub fn is_done(self) -> bool {
        if self.ctrl == 0 { return true }
        __mem.load_i64(self.ctrl, 24) != 0
    }

    /// Waits for the task to complete and returns its result value `T`.
    pub fn join(take self) -> T {
        let raw = task_ctrl_finish(self.ctrl)
        task_ctrl_release(self.ctrl)
        let box_p = __mem.stack_alloc(8)
        __mem.store_i64(box_p, 0, raw)
        let b = box_p as TaskValBox[T]
        b.val
    }

    /// Marks the task cancelled, joins its underlying worker safely, and releases resources.
    pub fn cancel(take self) {
        if self.ctrl != 0 {
            __mem.store_i64(self.ctrl, 24, 2)
            let _ = task_ctrl_finish(self.ctrl)
            task_ctrl_release(self.ctrl)
        }
    }
}

/// Structured concurrency scope created by `task.scope(...)`.
/// Guarantees every spawned task completes before the scope returns.
pub struct TaskScope {
    lock: i64,
    ctrls: Vec[i64],
}

impl TaskScope {
    /// Spawns a structured child task returning a linear `must Task[T]` handle.
    /// Runs deterministically under `with task.deterministic(seed)`, or on an
    /// OS thread under `with task.multi_thread()` / default native mode.
    pub fn spawn[T](mut self, body: fn() -> T) -> Task[T] {
        let c = task_ctrl_new()
        let is_det = __rt.sim_is_active() != 0
        if is_det {
            let v = body()
            let vb = TaskValBox[T] { val: v }
            let raw = __mem.load_i64(__mem.ptr_of(vb), 0)
            __mem.store_i64(c, 16, raw)
            __mem.store_i64(c, 24, 1)
        } else {
            let cb = task_snapshot_cb(__mem.ptr_of(body))
            let th = rt_core.grace_thread_spawn(cb)
            if th != 0 {
                __mem.store_i64(c, 0, th)
                __mem.store_i64(c, 8, cb)
                __mem.store_i64(c, 24, 0)
            } else {
                task_release_cb(cb)
                let v = body()
                let vb = TaskValBox[T] { val: v }
                __mem.store_i64(c, 16, __mem.load_i64(__mem.ptr_of(vb), 0))
                __mem.store_i64(c, 24, 1)
            }
        }
        while __atomic.xchg(__mem.ptr_of(self), 1) != 0 { __atomic.pause() }
        self.ctrls.push(c)
        __atomic.store(__mem.ptr_of(self), 0, 3)
        Task[T] { ctrl: c }
    }

    fn drain(mut self) {
        var i: i64 = 0
        while i < self.ctrls.len() {
            let c: i64 = self.ctrls[i]
            let _ = task_ctrl_finish(c)
            task_ctrl_release(c)
            i += 1
        }
        self.ctrls.clear()
    }
}

/// Runs `body(mut scope)` inside a structured concurrency scope, automatically
/// joining all child tasks before returning.
pub fn scope[R](body: fn(mut TaskScope) -> R) -> R {
    var sc = TaskScope { lock: 0, ctrls: Vec[i64].with_capacity(8) }
    defer sc.drain()
    body(mut sc)
}

/// Returns `true` if running inside `with task.deterministic(seed)`.
pub fn is_deterministic() -> bool {
    __rt.sim_is_active() != 0
}

/// Returns `true` if running inside `with task.multi_thread()`.
pub fn is_multi_thread() -> bool {
    __rt.mt_is_active() != 0
}

/// Suspends the current fiber/task for `dur_ns` nanoseconds (virtual time under `task.deterministic`).
pub fn sleep(dur_ns: i64) {
    rt_core.grace_task_sleep_ns(dur_ns)
}

/// Handler marker for `with task.deterministic(seed) { ... }`.
pub fn deterministic(seed: i64) -> i64 {
    seed
}

/// Handler marker for `with task.multi_thread() { ... }`.
pub fn multi_thread() -> i64 {
    0
}

/// Races two fallible computations returning `Result[T, E]`.
/// Returns the first `Result.Ok(v)` (waiting for the second if the first returns `Err`).
/// If both fail, returns the last `Result.Err(e)`.
pub fn race_ok[T, E](a: fn() -> Result[T, E], b: fn() -> Result[T, E]) -> Result[T, E] {
    let f0 = || -> i64 {
        let r = a()
        let pair = rt_alloc.grace_alloc(16)
        match r {
            .Ok(v) => {
                let vb = TaskValBox[T] { val: v }
                __mem.store_i64(pair, 0, 1)
                __mem.store_i64(pair, 8, __mem.load_i64(__mem.ptr_of(vb), 0))
            },
            .Err(e) => {
                let eb = TaskValBox[E] { val: e }
                __mem.store_i64(pair, 0, 0)
                __mem.store_i64(pair, 8, __mem.load_i64(__mem.ptr_of(eb), 0))
            },
        }
        pair
    }
    let f1 = || -> i64 {
        let r = b()
        let pair = rt_alloc.grace_alloc(16)
        match r {
            .Ok(v) => {
                let vb = TaskValBox[T] { val: v }
                __mem.store_i64(pair, 0, 1)
                __mem.store_i64(pair, 8, __mem.load_i64(__mem.ptr_of(vb), 0))
            },
            .Err(e) => {
                let eb = TaskValBox[E] { val: e }
                __mem.store_i64(pair, 0, 0)
                __mem.store_i64(pair, 8, __mem.load_i64(__mem.ptr_of(eb), 0))
            },
        }
        pair
    }
    let out = __mem.stack_alloc(16)
    __rt.sim_race_ok2(__mem.ptr_of(f0), __mem.ptr_of(f1), out)
    let ok = __mem.load_i64(out, 0)
    let raw = __mem.load_i64(out, 8)
    let slot = __mem.stack_alloc(8)
    __mem.store_i64(slot, 0, raw)
    if ok != 0 {
        let vb = slot as TaskValBox[T]
        return Result[T, E].Ok(vb.val)
    }
    let eb = slot as TaskValBox[E]
    Result[T, E].Err(eb.val)
}
