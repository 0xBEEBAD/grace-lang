//! Grace Bounded Finite-State Model Checker (`std.verify`).
//!
//! Blood `pkg/verify`-inspired breadth-first state-space exploration:
//! - Exhaustively explores reachable finite states up to `max_states` with O(1)
//!   visited-state deduplication (`HashSet` / `StrMap`).
//! - Evaluates invariants at every discovered state and reports the **shortest
//!   action trace** to any invariant violation or deadlock.
//! - Provides compact lane-packing (`pack2`/`pack4`/`pack8`) and state-hashing
//!   helpers plus concurrent actor/protocol interleaving exploration
//!   (`check_interleaving`, `check_interleaving_deadlock`).

use std.bits
use std.collections.{HashSet, StrMap}
use std.io
use std.str

fn verify_take_vec(take v: Vec[i64]) -> Vec[i64] { v }
fn verify_take_strvec(take v: StrVec) -> StrVec { v }

/// Structured outcome of a bounded BFS model check.
pub struct ModelResult {
    pub ok: bool,
    pub states_explored: i64,
    pub transitions: i64,
    pub violated_invariant: str,
    pub trace: StrVec,
    pub truncated: bool,
}

impl ModelResult {
    pub fn __drop(mut self) {
        let _t = verify_take_strvec(take self.trace)
    }

    /// Formats the counterexample action trace as `"step0 -> step1 -> ..."`.
    pub fn format_trace(self) -> str {
        let n = self.trace.len()
        if n == 0 { return "<initial state>" }
        var sb = StringBuilder.with_capacity(n * 16)
        var i: i64 = 0
        while i < n {
            if i > 0 { sb.push_str(" -> ") }
            sb.push_str(self.trace.get(i))
            i += 1
        }
        sb.finish()
    }

    /// Formats a multi-line human-readable verification report for `name`.
    pub fn format_report(self, name: str) -> str {
        var sb = StringBuilder.with_capacity(256)
        if self.ok {
            sb.push_str("model `")
            sb.push_str(name)
            sb.push_str("`: ok (")
            sb.push_i64(self.states_explored)
            sb.push_str(" states, ")
            sb.push_i64(self.transitions)
            sb.push_str(" transitions")
            if self.truncated { sb.push_str(", truncated at max_states") }
            sb.push_str(")")
            return sb.finish()
        }
        sb.push_str("model `")
        sb.push_str(name)
        sb.push_str("` violated invariant `")
        sb.push_str(self.violated_invariant)
        sb.push_str("` after ")
        sb.push_i64(self.states_explored)
        sb.push_str(" state(s), ")
        sb.push_i64(self.transitions)
        sb.push_str(" transition(s)\n  shortest trace (")
        sb.push_i64(self.trace.len())
        sb.push_str(" step(s)): ")
        sb.push_str(self.format_trace())
        sb.finish()
    }
}

/// Outgoing labeled transitions from a single packed `i64` state.
pub struct NextStates {
    pub states: Vec[i64],
    pub labels: StrVec,
}

impl NextStates {
    pub fn new() -> NextStates {
        NextStates {
            states: Vec[i64].with_capacity(8),
            labels: StrVec.with_capacity(8),
        }
    }

    pub fn with_capacity(cap: i64) -> NextStates {
        NextStates {
            states: Vec[i64].with_capacity(cap),
            labels: StrVec.with_capacity(cap),
        }
    }

    pub fn __drop(mut self) {
        let _s = verify_take_vec(take self.states)
        let _l = verify_take_strvec(take self.labels)
    }

    /// Appends an enabled transition `label -> next_state`.
    pub fn add(mut self, label: str, next_state: i64) {
        self.states.push(next_state)
        self.labels.push(label)
    }

    /// Clears all transitions while retaining allocated buffer capacity.
    pub fn clear(mut self) {
        self.states.clear()
        self.labels.clear()
    }

    /// Returns the number of outgoing transitions collected.
    pub fn len(self) -> i64 {
        self.states.len()
    }
}

/// Outgoing labeled transitions from a canonical `str`-encoded state.
pub struct NextStrStates {
    pub states: StrVec,
    pub labels: StrVec,
}

impl NextStrStates {
    pub fn new() -> NextStrStates {
        NextStrStates {
            states: StrVec.with_capacity(8),
            labels: StrVec.with_capacity(8),
        }
    }

    pub fn with_capacity(cap: i64) -> NextStrStates {
        NextStrStates {
            states: StrVec.with_capacity(cap),
            labels: StrVec.with_capacity(cap),
        }
    }

    pub fn __drop(mut self) {
        let _s = verify_take_strvec(take self.states)
        let _l = verify_take_strvec(take self.labels)
    }

    /// Appends an enabled transition `label -> next_state`.
    pub fn add(mut self, label: str, next_state: str) {
        self.states.push(next_state)
        self.labels.push(label)
    }

    /// Clears all transitions while retaining allocated capacity.
    pub fn clear(mut self) {
        self.states.clear()
        self.labels.clear()
    }

    /// Returns the number of outgoing transitions collected.
    pub fn len(self) -> i64 {
        self.states.len()
    }
}

// ===========================================================================
// State Packing & Hashing Helpers
// ===========================================================================

/// Packs two 32-bit unsigned lanes (`a` in bits 0..31, `b` in bits 32..63) into one `i64`.
@inline
pub fn pack2(a: i64, b: i64) -> i64 {
    (a & 0xFFFFFFFF) | ((b & 0xFFFFFFFF) << 32)
}

/// Unpacks lane 0 (bits 0..31) from a `pack2` state.
@inline
pub fn unpack2_0(s: i64) -> i64 {
    s & 0xFFFFFFFF
}

/// Unpacks lane 1 (bits 32..63) from a `pack2` state.
@inline
pub fn unpack2_1(s: i64) -> i64 {
    bits.lshr(s, 32) & 0xFFFFFFFF
}

/// Packs four 16-bit unsigned lanes (`0..65535`) into one `i64`.
@inline
pub fn pack4(a: i64, b: i64, c: i64, d: i64) -> i64 {
    (a & 0xFFFF) | ((b & 0xFFFF) << 16) | ((c & 0xFFFF) << 32) | ((d & 0xFFFF) << 48)
}

/// Unpacks 16-bit lane `idx` (`0..3`) from a `pack4` state.
@inline
pub fn unpack4(s: i64, idx: i64) -> i64 {
    bits.lshr(s, (idx & 3) * 16) & 0xFFFF
}

/// Replaces 16-bit lane `idx` (`0..3`) in `s` with `val & 0xFFFF`.
@inline
pub fn set_lane16(s: i64, idx: i64, val: i64) -> i64 {
    let sh = (idx & 3) * 16
    let mask = 0xFFFF << sh
    (s & ~mask) | ((val & 0xFFFF) << sh)
}

/// Packs eight 8-bit unsigned lanes (`0..255`) into one `i64`.
@inline
pub fn pack8(a: i64, b: i64, c: i64, d: i64, e: i64, f: i64, g: i64, h: i64) -> i64 {
    (a & 0xFF) |
        ((b & 0xFF) << 8) |
        ((c & 0xFF) << 16) |
        ((d & 0xFF) << 24) |
        ((e & 0xFF) << 32) |
        ((f & 0xFF) << 40) |
        ((g & 0xFF) << 48) |
        ((h & 0xFF) << 56)
}

/// Unpacks 8-bit lane `idx` (`0..7`) from a `pack8` state.
@inline
pub fn unpack8(s: i64, idx: i64) -> i64 {
    bits.lshr(s, (idx & 7) * 8) & 0xFF
}

/// Replaces 8-bit lane `idx` (`0..7`) in `s` with `val & 0xFF`.
@inline
pub fn set_lane8(s: i64, idx: i64, val: i64) -> i64 {
    let sh = (idx & 7) * 8
    let mask = 0xFF << sh
    (s & ~mask) | ((val & 0xFF) << sh)
}

/// Deterministic 64-bit state hash (FNV-1a + fmix64 avalanche) over a `Vec[i64]`.
pub fn hash_state_vec(v: Vec[i64]) -> i64 {
    var h: i64 = -3750763034362895579
    let n = v.len()
    var i: i64 = 0
    while i < n {
        var x = v[i]
        var k: i64 = 0
        while k < 8 {
            h = bits.mul_wrap(h ^ (x & 0xFF), 1099511628211)
            x = bits.lshr(x, 8)
            k += 1
        }
        i += 1
    }
    h = h ^ bits.lshr(h, 33)
    h = bits.mul_wrap(h, -49064778989728563)
    h = h ^ bits.lshr(h, 33)
    h = bits.mul_wrap(h, -4265267296055464877)
    h ^ bits.lshr(h, 33)
}

/// Deterministic 64-bit state hash (FNV-1a + fmix64 avalanche) over a string state.
pub fn hash_state_str(s: str) -> i64 {
    var h: i64 = -3750763034362895579
    let n = str.len(s)
    var i: i64 = 0
    while i < n {
        h = bits.mul_wrap(h ^ str.byte_at(s, i), 1099511628211)
        i += 1
    }
    h = h ^ bits.lshr(h, 33)
    h = bits.mul_wrap(h, -49064778989728563)
    h = h ^ bits.lshr(h, 33)
    h = bits.mul_wrap(h, -4265267296055464877)
    h ^ bits.lshr(h, 33)
}

// ===========================================================================
// Internal Trace Reconstruction
// ===========================================================================

fn reconstruct_trace(q_parent: Vec[i64], q_action: StrVec, from_idx: i64, final_label: str, has_final: bool) -> StrVec {
    var rev = StrVec.with_capacity(16)
    if has_final {
        rev.push(final_label)
    }
    var cur = from_idx
    while cur > 0 {
        rev.push(q_action.get(cur))
        cur = q_parent[cur]
    }
    let n = rev.len()
    var trace = StrVec.with_capacity(n)
    var i = n - 1
    while i >= 0 {
        trace.push(rev.get(i))
        i -= 1
    }
    trace
}

fn no_terminal_state(_s: i64) -> bool {
    false
}

fn bfs_core(
    init_state: i64,
    max_states: i64,
    step: fn(i64, mut NextStates),
    invariant: fn(i64) -> str,
    check_deadlock: bool,
    is_terminal: fn(i64) -> bool,
) -> ModelResult {
    let cap = if max_states < 1 { 1 } else { max_states }
    let init_cap = if cap < 256 { cap } else { 256 }

    var visited = HashSet.with_capacity(init_cap)
    var q_state = Vec[i64].with_capacity(init_cap)
    var q_parent = Vec[i64].with_capacity(init_cap)
    var q_action = StrVec.with_capacity(init_cap)
    var nexts = NextStates.with_capacity(8)

    let _ = visited.insert(init_state)
    q_state.push(init_state)
    q_parent.push(-1)
    q_action.push("")

    var states_explored: i64 = 1
    var transitions: i64 = 0
    var truncated = false

    let v0 = invariant(init_state)
    if str.len(v0) > 0 {
        return ModelResult {
            ok: false,
            states_explored: states_explored,
            transitions: transitions,
            violated_invariant: v0,
            trace: StrVec.new(),
            truncated: false,
        }
    }

    var head: i64 = 0
    while head < q_state.len() {
        let cur = q_state[head]
        nexts.clear()
        step(cur, mut nexts)
        let n_out = nexts.len()
        if check_deadlock && n_out == 0 && !is_terminal(cur) {
            let trace = reconstruct_trace(q_parent, q_action, head, "", false)
            return ModelResult {
                ok: false,
                states_explored: states_explored,
                transitions: transitions,
                violated_invariant: "deadlock",
                trace: trace,
                truncated: false,
            }
        }
        var i: i64 = 0
        while i < n_out {
            transitions += 1
            let ns = nexts.states[i]
            let lbl = nexts.labels.get(i)
            if !visited.contains(ns) {
                if states_explored >= cap {
                    truncated = true
                } else {
                    let _ = visited.insert(ns)
                    states_explored += 1
                    let viol = invariant(ns)
                    if str.len(viol) > 0 {
                        let trace = reconstruct_trace(q_parent, q_action, head, lbl, true)
                        return ModelResult {
                            ok: false,
                            states_explored: states_explored,
                            transitions: transitions,
                            violated_invariant: viol,
                            trace: trace,
                            truncated: false,
                        }
                    }
                    q_state.push(ns)
                    q_parent.push(head)
                    q_action.push(lbl)
                }
            }
            i += 1
        }
        head += 1
    }

    ModelResult {
        ok: true,
        states_explored: states_explored,
        transitions: transitions,
        violated_invariant: "",
        trace: StrVec.new(),
        truncated: truncated,
    }
}

// ===========================================================================
// Public Bounded BFS Model Checkers
// ===========================================================================

/// Explores reachable `i64`-encoded states via BFS up to `max_states`, checking
/// `invariant(state)` at every state. `invariant` returns `""` when valid or a
/// non-empty invariant name on violation. Returns the shortest counterexample trace.
pub fn check_model(
    init_state: i64,
    max_states: i64,
    step: fn(i64, mut NextStates),
    invariant: fn(i64) -> str,
) -> ModelResult {
    bfs_core(init_state, max_states, step, invariant, false, no_terminal_state)
}

/// Like `check_model`, and additionally reports `"deadlock"` whenever a reachable
/// state has zero outgoing transitions and `is_terminal(state)` is `false`.
pub fn check_model_deadlock(
    init_state: i64,
    max_states: i64,
    step: fn(i64, mut NextStates),
    invariant: fn(i64) -> str,
    is_terminal: fn(i64) -> bool,
) -> ModelResult {
    bfs_core(init_state, max_states, step, invariant, true, is_terminal)
}

/// Explores reachable canonical `str`-encoded states via BFS up to `max_states`
/// with exact `StrMap` deduplication, returning the shortest action trace to any
/// invariant violation.
pub fn check_str_model(
    init_state: str,
    max_states: i64,
    step: fn(str, mut NextStrStates),
    invariant: fn(str) -> str,
) -> ModelResult {
    let cap = if max_states < 1 { 1 } else { max_states }
    let init_cap = if cap < 256 { cap } else { 256 }

    var visited = StrMap.with_capacity(init_cap)
    var q_state = StrVec.with_capacity(init_cap)
    var q_parent = Vec[i64].with_capacity(init_cap)
    var q_action = StrVec.with_capacity(init_cap)
    var nexts = NextStrStates.with_capacity(8)

    visited.insert(init_state, 0)
    q_state.push(init_state)
    q_parent.push(-1)
    q_action.push("")

    var states_explored: i64 = 1
    var transitions: i64 = 0
    var truncated = false

    let v0 = invariant(init_state)
    if str.len(v0) > 0 {
        return ModelResult {
            ok: false,
            states_explored: states_explored,
            transitions: transitions,
            violated_invariant: v0,
            trace: StrVec.new(),
            truncated: false,
        }
    }

    var head: i64 = 0
    while head < q_state.len() {
        let cur = q_state.get(head)
        nexts.clear()
        step(cur, mut nexts)
        let n_out = nexts.len()
        var i: i64 = 0
        while i < n_out {
            transitions += 1
            let ns = nexts.states.get(i)
            let lbl = nexts.labels.get(i)
            if !visited.contains(ns) {
                if states_explored >= cap {
                    truncated = true
                } else {
                    visited.insert(ns, states_explored)
                    states_explored += 1
                    let viol = invariant(ns)
                    if str.len(viol) > 0 {
                        let trace = reconstruct_trace(q_parent, q_action, head, lbl, true)
                        return ModelResult {
                            ok: false,
                            states_explored: states_explored,
                            transitions: transitions,
                            violated_invariant: viol,
                            trace: trace,
                            truncated: false,
                        }
                    }
                    q_state.push(ns)
                    q_parent.push(head)
                    q_action.push(lbl)
                }
            }
            i += 1
        }
        head += 1
    }

    ModelResult {
        ok: true,
        states_explored: states_explored,
        transitions: transitions,
        violated_invariant: "",
        trace: StrVec.new(),
        truncated: truncated,
    }
}

// ===========================================================================
// Concurrent Actor / Protocol Interleaving Model Checkers
// ===========================================================================

fn interleaving_core(
    init_state: i64,
    num_actors: i64,
    max_states: i64,
    actor_step: fn(i64, i64, mut NextStates),
    invariant: fn(i64) -> str,
    check_deadlock: bool,
    is_terminal: fn(i64) -> bool,
) -> ModelResult {
    let cap = if max_states < 1 { 1 } else { max_states }
    let init_cap = if cap < 256 { cap } else { 256 }

    var visited = HashSet.with_capacity(init_cap)
    var q_state = Vec[i64].with_capacity(init_cap)
    var q_parent = Vec[i64].with_capacity(init_cap)
    var q_action = StrVec.with_capacity(init_cap)
    var actor_nexts = NextStates.with_capacity(8)

    let _ = visited.insert(init_state)
    q_state.push(init_state)
    q_parent.push(-1)
    q_action.push("")

    var states_explored: i64 = 1
    var transitions: i64 = 0
    var truncated = false

    let v0 = invariant(init_state)
    if str.len(v0) > 0 {
        return ModelResult {
            ok: false,
            states_explored: states_explored,
            transitions: transitions,
            violated_invariant: v0,
            trace: StrVec.new(),
            truncated: false,
        }
    }

    var head: i64 = 0
    while head < q_state.len() {
        let cur = q_state[head]
        var total_enabled: i64 = 0
        var aid: i64 = 0
        while aid < num_actors {
            actor_nexts.clear()
            actor_step(cur, aid, mut actor_nexts)
            let n_out = actor_nexts.len()
            total_enabled += n_out
            var i: i64 = 0
            while i < n_out {
                transitions += 1
                let ns = actor_nexts.states[i]
                let raw_lbl = actor_nexts.labels.get(i)
                if !visited.contains(ns) {
                    if states_explored >= cap {
                        truncated = true
                    } else {
                        let _ = visited.insert(ns)
                        states_explored += 1
                        var sb = StringBuilder.with_capacity(str.len(raw_lbl) + 8)
                        sb.push_byte(65) // 'A'
                        sb.push_i64(aid)
                        sb.push_byte(58) // ':'
                        sb.push_str(raw_lbl)
                        let tagged_lbl = sb.finish()
                        let viol = invariant(ns)
                        if str.len(viol) > 0 {
                            let trace = reconstruct_trace(q_parent, q_action, head, tagged_lbl, true)
                            return ModelResult {
                                ok: false,
                                states_explored: states_explored,
                                transitions: transitions,
                                violated_invariant: viol,
                                trace: trace,
                                truncated: false,
                            }
                        }
                        q_state.push(ns)
                        q_parent.push(head)
                        q_action.push(tagged_lbl)
                    }
                }
                i += 1
            }
            aid += 1
        }
        if check_deadlock && total_enabled == 0 && !is_terminal(cur) {
            let trace = reconstruct_trace(q_parent, q_action, head, "", false)
            return ModelResult {
                ok: false,
                states_explored: states_explored,
                transitions: transitions,
                violated_invariant: "deadlock",
                trace: trace,
                truncated: false,
            }
        }
        head += 1
    }

    ModelResult {
        ok: true,
        states_explored: states_explored,
        transitions: transitions,
        violated_invariant: "",
        trace: StrVec.new(),
        truncated: truncated,
    }
}

/// Explores all concurrent interleavings of `num_actors` actors (`actor_id` in
/// `0..num_actors`) up to `max_states`, tagging trace steps as `"A<id>:<action>"`
/// and returning the shortest interleaving trace to any invariant violation.
pub fn check_interleaving(
    init_state: i64,
    num_actors: i64,
    max_states: i64,
    actor_step: fn(i64, i64, mut NextStates),
    invariant: fn(i64) -> str,
) -> ModelResult {
    interleaving_core(init_state, num_actors, max_states, actor_step, invariant, false, no_terminal_state)
}

/// Like `check_interleaving`, and additionally flags `"deadlock"` if all actors
/// are blocked (`0` enabled transitions) in a non-terminal state.
pub fn check_interleaving_deadlock(
    init_state: i64,
    num_actors: i64,
    max_states: i64,
    actor_step: fn(i64, i64, mut NextStates),
    invariant: fn(i64) -> str,
    is_terminal: fn(i64) -> bool,
) -> ModelResult {
    interleaving_core(init_state, num_actors, max_states, actor_step, invariant, true, is_terminal)
}

/// Asserts that `res.ok` is `true`, printing a formatted counterexample trace
/// to stderr and trapping on violation.
pub fn assert_model_ok(name: str, res: ModelResult) {
    if !res.ok {
        let report = res.format_report(name)
        io.eprintln(report)
        assert(false, report)
    }
}
