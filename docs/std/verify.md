# `std.verify`

```grace
use std.verify
```

Grace Bounded Finite-State Model Checker (`std.verify`).

Blood `pkg/verify`-inspired breadth-first state-space exploration:
- Exhaustively explores reachable finite states up to `max_states` with O(1)
  visited-state deduplication (`HashSet` / `StrMap`).
- Evaluates invariants at every discovered state and reports the **shortest
  action trace** to any invariant violation or deadlock.
- Provides compact lane-packing (`pack2`/`pack4`/`pack8`) and state-hashing
  helpers plus concurrent actor/protocol interleaving exploration
  (`check_interleaving`, `check_interleaving_deadlock`).

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/verify.grace)

## Types & Structs

### `ModelResult` · [L21](https://github.com/egoist/grace/blob/master/std/verify.grace#L21)

```grace
pub struct ModelResult {
    pub ok: bool,
    pub states_explored: i64,
    pub transitions: i64,
    pub violated_invariant: str,
    pub trace: StrVec,
    pub truncated: bool,
}
```

Structured outcome of a bounded BFS model check.

### `NextStates` · [L81](https://github.com/egoist/grace/blob/master/std/verify.grace#L81)

```grace
pub struct NextStates {
    pub states: Vec[i64],
    pub labels: StrVec,
}
```

Outgoing labeled transitions from a single packed `i64` state.

### `NextStrStates` · [L125](https://github.com/egoist/grace/blob/master/std/verify.grace#L125)

```grace
pub struct NextStrStates {
    pub states: StrVec,
    pub labels: StrVec,
}
```

Outgoing labeled transitions from a canonical `str`-encoded state.

## Functions

### `pack2` · [L174](https://github.com/egoist/grace/blob/master/std/verify.grace#L174)

```grace
pub fn pack2(a: i64, b: i64) -> i64
```

Packs two 32-bit unsigned lanes (`a` in bits 0..31, `b` in bits 32..63) into one `i64`.

### `unpack2_0` · [L180](https://github.com/egoist/grace/blob/master/std/verify.grace#L180)

```grace
pub fn unpack2_0(s: i64) -> i64
```

Unpacks lane 0 (bits 0..31) from a `pack2` state.

### `unpack2_1` · [L186](https://github.com/egoist/grace/blob/master/std/verify.grace#L186)

```grace
pub fn unpack2_1(s: i64) -> i64
```

Unpacks lane 1 (bits 32..63) from a `pack2` state.

### `pack4` · [L192](https://github.com/egoist/grace/blob/master/std/verify.grace#L192)

```grace
pub fn pack4(a: i64, b: i64, c: i64, d: i64) -> i64
```

Packs four 16-bit unsigned lanes (`0..65535`) into one `i64`.

### `unpack4` · [L198](https://github.com/egoist/grace/blob/master/std/verify.grace#L198)

```grace
pub fn unpack4(s: i64, idx: i64) -> i64
```

Unpacks 16-bit lane `idx` (`0..3`) from a `pack4` state.

### `set_lane16` · [L204](https://github.com/egoist/grace/blob/master/std/verify.grace#L204)

```grace
pub fn set_lane16(s: i64, idx: i64, val: i64) -> i64
```

Replaces 16-bit lane `idx` (`0..3`) in `s` with `val & 0xFFFF`.

### `pack8` · [L212](https://github.com/egoist/grace/blob/master/std/verify.grace#L212)

```grace
pub fn pack8(a: i64, b: i64, c: i64, d: i64, e: i64, f: i64, g: i64, h: i64) -> i64
```

Packs eight 8-bit unsigned lanes (`0..255`) into one `i64`.

### `unpack8` · [L225](https://github.com/egoist/grace/blob/master/std/verify.grace#L225)

```grace
pub fn unpack8(s: i64, idx: i64) -> i64
```

Unpacks 8-bit lane `idx` (`0..7`) from a `pack8` state.

### `set_lane8` · [L231](https://github.com/egoist/grace/blob/master/std/verify.grace#L231)

```grace
pub fn set_lane8(s: i64, idx: i64, val: i64) -> i64
```

Replaces 8-bit lane `idx` (`0..7`) in `s` with `val & 0xFF`.

### `hash_state_vec` · [L238](https://github.com/egoist/grace/blob/master/std/verify.grace#L238)

```grace
pub fn hash_state_vec(v: Vec[i64]) -> i64
```

Deterministic 64-bit state hash (FNV-1a + fmix64 avalanche) over a `Vec[i64]`.

### `hash_state_str` · [L260](https://github.com/egoist/grace/blob/master/std/verify.grace#L260)

```grace
pub fn hash_state_str(s: str) -> i64
```

Deterministic 64-bit state hash (FNV-1a + fmix64 avalanche) over a string state.

### `check_model` · [L408](https://github.com/egoist/grace/blob/master/std/verify.grace#L408)

```grace
pub fn check_model(
    init_state: i64,
    max_states: i64,
    step: fn(i64, mut NextStates),
    invariant: fn(i64) -> str,
) -> ModelResult
```

Explores reachable `i64`-encoded states via BFS up to `max_states`, checking
`invariant(state)` at every state. `invariant` returns `""` when valid or a
non-empty invariant name on violation. Returns the shortest counterexample trace.

### `check_model_deadlock` · [L419](https://github.com/egoist/grace/blob/master/std/verify.grace#L419)

```grace
pub fn check_model_deadlock(
    init_state: i64,
    max_states: i64,
    step: fn(i64, mut NextStates),
    invariant: fn(i64) -> str,
    is_terminal: fn(i64) -> bool,
) -> ModelResult
```

Like `check_model`, and additionally reports `"deadlock"` whenever a reachable
state has zero outgoing transitions and `is_terminal(state)` is `false`.

### `check_str_model` · [L432](https://github.com/egoist/grace/blob/master/std/verify.grace#L432)

```grace
pub fn check_str_model(
    init_state: str,
    max_states: i64,
    step: fn(str, mut NextStrStates),
    invariant: fn(str) -> str,
) -> ModelResult
```

Explores reachable canonical `str`-encoded states via BFS up to `max_states`
with exact `StrMap` deduplication, returning the shortest action trace to any
invariant violation.

### `check_interleaving` · [L635](https://github.com/egoist/grace/blob/master/std/verify.grace#L635)

```grace
pub fn check_interleaving(
    init_state: i64,
    num_actors: i64,
    max_states: i64,
    actor_step: fn(i64, i64, mut NextStates),
    invariant: fn(i64) -> str,
) -> ModelResult
```

Explores all concurrent interleavings of `num_actors` actors (`actor_id` in
`0..num_actors`) up to `max_states`, tagging trace steps as `"A<id>:<action>"`
and returning the shortest interleaving trace to any invariant violation.

### `check_interleaving_deadlock` · [L647](https://github.com/egoist/grace/blob/master/std/verify.grace#L647)

```grace
pub fn check_interleaving_deadlock(
    init_state: i64,
    num_actors: i64,
    max_states: i64,
    actor_step: fn(i64, i64, mut NextStates),
    invariant: fn(i64) -> str,
    is_terminal: fn(i64) -> bool,
) -> ModelResult
```

Like `check_interleaving`, and additionally flags `"deadlock"` if all actors
are blocked (`0` enabled transitions) in a non-terminal state.

### `assert_model_ok` · [L660](https://github.com/egoist/grace/blob/master/std/verify.grace#L660)

```grace
pub fn assert_model_ok(name: str, res: ModelResult)
```

Asserts that `res.ok` is `true`, printing a formatted counterexample trace
to stderr and trapping on violation.

## Methods

### `ModelResult.format_trace` · [L36](https://github.com/egoist/grace/blob/master/std/verify.grace#L36)

```grace
pub fn format_trace(self) -> str
```

Formats the counterexample action trace as `"step0 -> step1 -> ..."`.

### `ModelResult.format_report` · [L50](https://github.com/egoist/grace/blob/master/std/verify.grace#L50)

```grace
pub fn format_report(self, name: str) -> str
```

Formats a multi-line human-readable verification report for `name`.

### `NextStates.new` · [L87](https://github.com/egoist/grace/blob/master/std/verify.grace#L87)

```grace
pub fn new() -> NextStates
```

### `NextStates.with_capacity` · [L94](https://github.com/egoist/grace/blob/master/std/verify.grace#L94)

```grace
pub fn with_capacity(cap: i64) -> NextStates
```

### `NextStates.add` · [L107](https://github.com/egoist/grace/blob/master/std/verify.grace#L107)

```grace
pub fn add(mut self, label: str, next_state: i64)
```

Appends an enabled transition `label -> next_state`.

### `NextStates.clear` · [L113](https://github.com/egoist/grace/blob/master/std/verify.grace#L113)

```grace
pub fn clear(mut self)
```

Clears all transitions while retaining allocated buffer capacity.

### `NextStates.len` · [L119](https://github.com/egoist/grace/blob/master/std/verify.grace#L119)

```grace
pub fn len(self) -> i64
```

Returns the number of outgoing transitions collected.

### `NextStrStates.new` · [L131](https://github.com/egoist/grace/blob/master/std/verify.grace#L131)

```grace
pub fn new() -> NextStrStates
```

### `NextStrStates.with_capacity` · [L138](https://github.com/egoist/grace/blob/master/std/verify.grace#L138)

```grace
pub fn with_capacity(cap: i64) -> NextStrStates
```

### `NextStrStates.add` · [L151](https://github.com/egoist/grace/blob/master/std/verify.grace#L151)

```grace
pub fn add(mut self, label: str, next_state: str)
```

Appends an enabled transition `label -> next_state`.

### `NextStrStates.clear` · [L157](https://github.com/egoist/grace/blob/master/std/verify.grace#L157)

```grace
pub fn clear(mut self)
```

Clears all transitions while retaining allocated capacity.

### `NextStrStates.len` · [L163](https://github.com/egoist/grace/blob/master/std/verify.grace#L163)

```grace
pub fn len(self) -> i64
```

Returns the number of outgoing transitions collected.

