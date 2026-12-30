# `std.prop`

```grace
use std.prop
```

Grace Property-Based Testing with Choice-Tape Shrinking (`std.prop`).

Hypothesis / Blood `std.Tape`-inspired deterministic property testing:
- `Tape`: deterministic `xorshift64*` / `splitmix64` PRNG backed by a
  recordable choice stream (`Vec[i64]`) with seamless replay mode.
- Generators: `pick`, `range`, `bool`, `ascii_str`, `vec_i64`, `bytes`, `choice_idx`.
- Automatic shortlex choice-tape shrinking on failure:
  suffix truncation, chunk deletion, length-decrement + element deletion,
  chunk zeroing, non-monotonic-safe binary search toward 0, and inversion swaps.
- Reproducible `--seed` / `GRACE_PROP_SEED` support and `prop.replay(...)`.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/prop.grace)

## Types & Structs

### `Tape` · [L90](https://github.com/egoist/grace/blob/master/std/prop.grace#L90)

```grace
pub struct Tape {
    pub seed_val: i64,
    pub rng_state: i64,
    pub replaying: bool,
    pub pos: i64,
    pub choices: Vec[i64],
    pub replay_choices: Vec[i64],
}
```

Deterministic record/replay choice tape backed by `xorshift64*` + `splitmix64`.

Every generator method draws non-negative bounded integers through `pick`,
recording the exact choice sequence in `choices` so the shrinker operates
directly on the choice tape independently of the user's data types.

### `PropResult` · [L279](https://github.com/egoist/grace/blob/master/std/prop.grace#L279)

```grace
pub struct PropResult {
    pub passed: bool,
    pub trials: i64,
    pub seed: i64,
    pub original_choices: Vec[i64],
    pub shrunk_choices: Vec[i64],
    pub shrink_steps: i64,
}
```

Structured outcome of a property-based test run.

## Functions

### `splitmix64` · [L39](https://github.com/egoist/grace/blob/master/std/prop.grace#L39)

```grace
pub fn splitmix64(x: i64) -> i64
```

Pure SplitMix64 64-bit mixer used to derive per-trial seeds and initialize PRNG state.

### `parse_seed_flag` · [L59](https://github.com/egoist/grace/blob/master/std/prop.grace#L59)

```grace
pub fn parse_seed_flag(default_seed: i64) -> i64
```

Parses `--seed <N>` or `--seed=<N>` from process CLI arguments, falling back
to the `GRACE_PROP_SEED` environment variable, or `default_seed` if unset.

### `format_choices` · [L296](https://github.com/egoist/grace/blob/master/std/prop.grace#L296)

```grace
pub fn format_choices(choices: Vec[i64]) -> str
```

Formats a choice vector as `"[c0, c1, ...]"`.

### `format_failure` · [L311](https://github.com/egoist/grace/blob/master/std/prop.grace#L311)

```grace
pub fn format_failure(name: str, res: PropResult) -> str
```

Formats a human-readable failure report including replay seed and shrunk tape.

### `check_with_seed` · [L587](https://github.com/egoist/grace/blob/master/std/prop.grace#L587)

```grace
pub fn check_with_seed(name: str, seed: i64, trials: i64, f: fn(mut Tape) -> bool) -> PropResult
```

Runs `trials` randomized property trials seeded deterministically from `seed`.
On the first failure, automatically shrinks the choice tape to a minimal
counterexample and returns a structured `PropResult`.

### `check` · [L621](https://github.com/egoist/grace/blob/master/std/prop.grace#L621)

```grace
pub fn check(name: str, trials: i64, f: fn(mut Tape) -> bool) -> PropResult
```

Runs `trials` randomized property trials using `--seed` / `GRACE_PROP_SEED`
if provided, or a deterministic seed derived from `name`.

### `replay` · [L627](https://github.com/egoist/grace/blob/master/std/prop.grace#L627)

```grace
pub fn replay(name: str, choices: Vec[i64], f: fn(mut Tape) -> bool) -> bool
```

Replays a previously recorded (or shrunk) choice tape directly against `f`.

### `assert_holds` · [L635](https://github.com/egoist/grace/blob/master/std/prop.grace#L635)

```grace
pub fn assert_holds(name: str, trials: i64, f: fn(mut Tape) -> bool)
```

Runs `check(name, trials, f)` and traps with a detailed failure + replay
seed + shrunk counterexample report if any trial fails.

### `assert_holds_with_seed` · [L647](https://github.com/egoist/grace/blob/master/std/prop.grace#L647)

```grace
pub fn assert_holds_with_seed(name: str, seed: i64, trials: i64, f: fn(mut Tape) -> bool)
```

Runs `check_with_seed(name, seed, trials, f)` and traps with a detailed failure
report on counterexample.

## Methods

### `Tape.from_seed` · [L101](https://github.com/egoist/grace/blob/master/std/prop.grace#L101)

```grace
pub fn from_seed(seed: i64) -> Tape
```

Creates a generating tape deterministically seeded from `seed`.

### `Tape.from_choices` · [L115](https://github.com/egoist/grace/blob/master/std/prop.grace#L115)

```grace
pub fn from_choices(choices: Vec[i64]) -> Tape
```

Creates a replay tape that feeds recorded `choices` back to the property.

### `Tape.next_u64` · [L133](https://github.com/egoist/grace/blob/master/std/prop.grace#L133)

```grace
pub fn next_u64(mut self) -> i64
```

Advances the internal `xorshift64*` state and returns a 64-bit pseudorandom word.

### `Tape.pick` · [L143](https://github.com/egoist/grace/blob/master/std/prop.grace#L143)

```grace
pub fn pick(mut self, bound: i64) -> i64
```

Draws an integer `r` with `0 <= r < bound` (returns `0` if `bound <= 1`).

### `Tape.range` · [L174](https://github.com/egoist/grace/blob/master/std/prop.grace#L174)

```grace
pub fn range(mut self, lo: i64, hi: i64) -> i64
```

Draws an integer `r` in the inclusive interval `[lo, hi]` (`lo <= r <= hi`).

Maps choices bijectively so shrinking choices toward `0` shrinks `r`
toward `0` (when `lo <= 0 <= hi`), `lo` (when `lo > 0`), or `hi` (when `hi < 0`).

### `Tape.bool` · [L216](https://github.com/egoist/grace/blob/master/std/prop.grace#L216)

```grace
pub fn bool(mut self) -> bool
```

Draws a boolean (`false` shrinks before `true`).

### `Tape.ascii_str` · [L221](https://github.com/egoist/grace/blob/master/std/prop.grace#L221)

```grace
pub fn ascii_str(mut self, max_len: i64) -> str
```

Draws a printable ASCII string of length `0..=max_len`.

### `Tape.vec_i64` · [L237](https://github.com/egoist/grace/blob/master/std/prop.grace#L237)

```grace
pub fn vec_i64(mut self, max_len: i64, lo: i64, hi: i64) -> Vec[i64]
```

Draws a `Vec[i64]` of length `0..=max_len` with elements in `[lo, hi]`.

### `Tape.bytes` · [L252](https://github.com/egoist/grace/blob/master/std/prop.grace#L252)

```grace
pub fn bytes(mut self, max_len: i64) -> Bytes
```

Draws a `Bytes` buffer of length `0..=max_len`.

### `Tape.choices_len` · [L267](https://github.com/egoist/grace/blob/master/std/prop.grace#L267)

```grace
pub fn choices_len(self) -> i64
```

Returns the number of choices recorded so far.

### `Tape.choice_at` · [L272](https://github.com/egoist/grace/blob/master/std/prop.grace#L272)

```grace
pub fn choice_at(self, idx: i64) -> i64
```

Returns the `idx`-th recorded choice (or `0` if out of range).

