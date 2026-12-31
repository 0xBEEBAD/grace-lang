# `std.wasm_sandbox`

```grace
use std.wasm_sandbox
```

Pure-Grace In-Process Wasm32 SFI Sandbox Runtime (`std.wasm_sandbox`).

Executes untrusted Wasm32 modules (such as `extern (sandbox: wasm)` foreign
libraries or compiled `--target wasm32` plugins) inside an isolated, strictly
bounds-checked linear memory sandbox. Out-of-bounds memory accesses, division
by zero, and `unreachable` instructions trap cleanly inside the sandbox and
can never read or corrupt the host Grace process's heap.

[View source on GitHub ↗](https://github.com/egoist/grace/blob/master/std/wasm_sandbox.grace)

## Types & Structs

### `WasmSandbox` · [L85](https://github.com/egoist/grace/blob/master/std/wasm_sandbox.grace#L85)

```grace
pub struct WasmSandbox {
    wasm: Bytes,
    // Parsed sections
    type_nparams: Vec[i64],
    type_nres: Vec[i64],
    fn_type: Vec[i64],
    fn_code_st: Vec[i64],
    fn_code_en: Vec[i64],
    fn_nlocals: Vec[i64],
    exports_fn: StrMap,
    // Isolated linear memory & globals
    mem: Bytes,
    mem_pages: i64,
    mem_max_pages: i64,
    globals: Vec[i64],
    // Trap status (non-empty when sandbox trapped)
    trap_msg: str,
    step_limit: i64,
}
```

Isolated in-process Wasm32 SFI sandbox instance.

## Methods

### `WasmSandbox.load` · [L107](https://github.com/egoist/grace/blob/master/std/wasm_sandbox.grace#L107)

```grace
pub fn load(wasm_bytes: Bytes) -> WasmSandbox
```

Decodes and instantiates a Wasm32 binary module in an isolated SFI sandbox.

### `WasmSandbox.trapped` · [L260](https://github.com/egoist/grace/blob/master/std/wasm_sandbox.grace#L260)

```grace
pub fn trapped(self) -> bool
```

Returns `true` if the last load or invocation trapped.

### `WasmSandbox.last_trap` · [L265](https://github.com/egoist/grace/blob/master/std/wasm_sandbox.grace#L265)

```grace
pub fn last_trap(self) -> str
```

Returns the trap message from the last trap (or `""` if none).

### `WasmSandbox.mem_len` · [L270](https://github.com/egoist/grace/blob/master/std/wasm_sandbox.grace#L270)

```grace
pub fn mem_len(self) -> i64
```

Returns the current isolated linear memory size in bytes.

### `WasmSandbox.read_mem` · [L275](https://github.com/egoist/grace/blob/master/std/wasm_sandbox.grace#L275)

```grace
pub fn read_mem(self, off: i64, len: i64) -> Bytes
```

Copies bytes out of the sandbox's isolated linear memory (bounds-checked).

### `WasmSandbox.write_mem` · [L283](https://github.com/egoist/grace/blob/master/std/wasm_sandbox.grace#L283)

```grace
pub fn write_mem(mut self, off: i64, data: Bytes) -> bool
```

Writes bytes into the sandbox's isolated linear memory (returns false if OOB).

### `WasmSandbox.call` · [L296](https://github.com/egoist/grace/blob/master/std/wasm_sandbox.grace#L296)

```grace
pub fn call(mut self, name: str, args: Vec[i64]) -> i64
```

Invokes exported function `name` with `args` inside the SFI sandbox.
Returns the `i64`/`i32` result (or `0` on trap — inspect `.trapped()` / `.last_trap()`).

